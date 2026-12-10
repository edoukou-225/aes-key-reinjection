# AD Migration: restore Kerberos AES keys for migrated accounts — no reset, cross-realm

*🇫🇷 Version française : [`METHOD.md`](METHOD.md)*

> **Public / anonymized version.** Method and tooling to give back **AES** Kerberos keys to accounts that, after a migration, are left with only their NT hash (RC4) — **without resetting passwords or involving users**, even when the domain is **renamed**. Validated in a lab; **not supported by Microsoft** (see warnings).

> ✅ **Fully reproduced** in a neutral `OLD.LOCAL` / `NEW.LOCAL` lab (from the single-account proof to the 2-DC cycle, on Windows Server 2022) — see [`PROOFS.en.md`](PROOFS.en.md) and [`../lab/README.en.md`](../lab/README.en.md).

> ⚠️ **Read first.** This method edits the `ntds.dit` database offline and handles domain secrets. It is **unsupported by Microsoft**, **high-risk**, and meant for experienced AD administrators, in a **maintenance window**, backed by **tested backups** and a security review (PASSI audit or equivalent). Any copy of `ntds.dit` / `SYSTEM` hive / IFM = **all of the domain's secrets** → mandatory **Tier-0** handling. Test in an isolated lab first.

## Quick glossary

- **AES / RC4** — Kerberos key encryption algorithms. AES (etypes 17/18) = modern and secure; RC4 (etype 23) = legacy, to be disabled.
- **NT hash** — the password fingerprint, basis of the RC4 key. This is what ADMT copies during a migration.
- **etype** — identifier of a Kerberos ticket/key encryption type (`0x12` = AES256, `0x11` = AES128, `0x17` = RC4).
- **Salt** — string mixed with the password to derive the AES key: `REALM (UPPERCASE) + account name`.
- **Realm** — the domain's DNS name in UPPERCASE, as Kerberos sees it.
- **NTDS / `ntds.dit`** — the Active Directory database (it holds the secrets).
- **IFM** — *Install From Media*: a consistent **offline** copy of `ntds.dit` + the `SYSTEM` hive.
- **KDC** — the domain controller's Kerberos service that issues tickets.
- **DCSync** — reading secrets via replication (monitored by SOCs).
- **Tier-0 (T0)** — the most sensitive administration tier: what controls AD.

---

## 1. The problem

During an AD migration (ADMT/PES, or any sync that only carries the NT hash), only the **NT hash** (RC4 key, etype 23) is transferred. The **AES Kerberos keys** (etypes 17/18) are **not** copied. As long as the domain controllers accept RC4, those accounts still work. Once the DCs **refuse** it ("Configure encryption types allowed for Kerberos" policy limited to AES), those accounts can no longer authenticate with Kerberos: in the lab, request refused with code `0xE`, no common encryption type. Accounts **created natively** in the target don't have the issue (AES generated at creation).

## 2. What is cryptographically impossible

You cannot "convert" an NT hash into an AES key.

```
AES key  = PBKDF2-HMAC-SHA1( cleartext_password, salt, 4096 iterations )   [RFC 3962]
NT hash  = MD4( password )   — unsalted, one-way
```

The cleartext and the salt, both required to compute AES, are **not contained** in the NT hash. No `NT hash → AES key` function exists. AES keys only appear at a **cleartext password event** (change/reset/sync) **or** if they already exist elsewhere and you re-import them.

## 3. The idea: the AES keys already exist in the source database

At every password set/change at functional level **≥ 2008**, the DC generates **all** supported keys **at once**: NT hash (RC4) **and** AES128/256 keys, side by side in `supplementalCredentials`. So for any account whose password changed after the DFL 2008 move (≈ 2010-2013 for most estates), **the AES keys already exist in the source NTDS** — ADMT simply didn't copy them. We can re-extract and reinject them.

**Three populations follow, and the tool separates them automatically:**
- **Population C — recoverable (`C_Reinject`)**: accounts whose AES keys **exist in the source**. We reinject them → AES restored **without reset**. This is the **vast majority** of active users.
- **Population B — irreducible (`B_PasswordEvent`)**: accounts with **no AES even in the source** (dormant, password never changed in > 12-15 years). No key to copy → only a **password event** (sync / change / reset) fixes them. We **measure it beforehand**, to know what will remain to handle otherwise.
- **Population P — password changed since the migration (`MdpDifferent`)**: the source only holds the **old** password. Reinjecting it would **bring it back** and lock the user out. The tool **never** writes it. If the change happened in the target, the AES keys were generated there anyway.

## 4. The salt, and the domain rename

An AES key is **salted**: `salt = REALM (DNS name in UPPERCASE) + principal name`. If the migration **renames the domain** (realm), the "default" salt changes. The source key is then valid in the target only if **the target KDC advertises the original (source) salt** we copy to it, so that the user's unchanged password derives the copied key. This is the point no documentation explicitly guarantees — and that the lab settled (§6).

## 5. Solution: offline reinjection, salt preserved

**Primitive:** `Set-ADDBAccountPasswordHash -NTHash <src> -SupplementalCredentials <src>` (DSInternals) writes, into an **offline** `ntds.dit`, both the NT hash **and** the full `supplementalCredentials` structure (AES keys + salt). Since the cmdlet has no cleartext, it recomputes nothing: it rewrites the key bytes and the salt **as-is** (re-encapsulated under the target boot key). The **original salt is therefore preserved**. The DSInternals documentation states that the cmdlet "also enables cross-database / cross-forest password migration without the requirement of a domain trust being in place."

**Identical-hash rule.** The injector writes an account only if its NT hash is **the same** in the source and in the target. Same hash = same password: only the AES keys are added. Different hash = changed password, or a **namesake** (two people with the same `sAMAccountName`): the account is skipped. Hashes are compared in memory, never displayed or logged.

**Side effects, unavoidable with this cmdlet**, on every written account:
- `pwdLastSet` becomes the injection date: the **password age restarts from zero**, and a pending "must change password at next logon" is lifted. The previous value is kept in the log (`CiblePwdLastSet`, empty = change was required).
- the **password history** is reduced to the current password.

## 6. Lab validation

### 6.1 Test bench
- **Source:** domain `OLD.LOCAL` (realm `OLD.LOCAL`).
- **Target:** domain `NEW.LOCAL` (realm `NEW.LOCAL`) — **different name = genuine cross-realm test**. Two DCs: `DC1` (PDC/FSMO) and `DC2`.
- **Versions:** Windows Server 2022 (build 20348.5870), DSInternals 7.2. Details in [`PROOFS.en.md`](PROOFS.en.md).
- Databases read **offline** via IFM copy (`ntdsutil "activate instance ntds" "ifm" "create full <folder>"`), DSInternals module.

### 6.2 Primitive — 1 account, cross-realm
1. Source `c0000001`: `AES256 + AES128` present, salt `OLD.LOCALc0000001`.
2. Target `c0000001` brought to the "ADMT-migrated" state (NT hash only, AES wiped via `Set-SamAccountPasswordHash`) → **`RC4_ONLY`**.
3. Offline injection of the source keys (NT + `supplementalCredentials`) into the target DB → **`AES_OK`**, salt kept as `OLD.LOCAL…` (not `NEW.LOCAL…`).
4. **Pure Kerberos** logon (`Test-KerberosBind`), password **unchanged** → **success**, on both DCs, then **from a member machine** to a DC that **refuses RC4**, SMB share included.

**Evidence:** event `4768`, code `0x0`, **`PreAuthEncryptionType = 0x12`** (AES256). On the AES-only DC, the **same account** is refused before the injection (`0xE`) and accepted after it; an account that was never reinjected is still refused. The `TicketEncryptionType` field and the session key prove nothing: see §9.5.

**Conclusion:** the target KDC (renamed realm) **advertises the copied source salt**. Cross-realm reinjection works, without reset, transparent to the user.

### 6.3 Bulk & full cycle
- **Progressive ramp-up** (up to 10,000 lab accounts matched by `sAMAccountName`, versions before v4): **0 errors**, sampled `AES_OK` + source salt.
- **Full real cycle across 2 DCs**: injection of the whole scope into `DC1`'s **live database** (NTDS stopped), local validation, then **opening replication** toward `DC2` → **both DCs serve AES** with the reinjected key. This is exactly what ADMT does not do.

Automatic classification, visible from the **dry-run** and in the log:

| Scenario | Meaning | Written? |
|---|---|---|
| `C_Reinject` | AES in the source, same NT hash, no AES in the target | **yes** |
| `MdpDifferent` | different NT hash: changed password, or a namesake | no |
| `DejaAES` | same NT hash, the target already has its AES keys | no |
| `B_PasswordEvent` | no AES in the source | no |
| `SelfHealing` | computer account, gMSA, trust | no |
| `Exclu` | built-in account (RID < 1000, on the source **or** target side), `-ExcludeSam` | no |
| `AbsentCible` | no account with that name in the target | no |

## 7. Tooling (PowerShell module)

| Script | Role |
|---|---|
| `Measure-KerberosKeyState.ps1` | **Generic** audit: per-account real key state (AES/RC4/salt), **streamed** to CSV + summary (scales). `Compare-KerberosKeyState`: source/target diff (`LOST_AES`, `SOURCE_NO_AES`, `SaltChanged`). |
| `Test-KerberosAesCrossRealm.ps1` | `Show-KeyState` (single-account measure), `Invoke-OfflineKeyCopy` (single-account injection on a live DB: stop/restart NTDS **+ dependents incl. the KDC**), `Test-KerberosBind` (pure Kerberos logon), `Get-KerberosLogonVerdict` (**reads** 4768/4771: `AES_PROUVE` = AES proven, `PAS_AES` = no AES, `NON_CONCLUANT` = inconclusive, `ECHEC` = failure, `AUCUN` = no event). |
| `Invoke-AesKeyReinjection.ps1` | **Bulk injector, two passes**: (1) index the target, read the source, classify (§6.3) and collect C accounts; (2) **pipeline write** (target DB opened **once**). **Dry-run by default**, `-Limit n`, **`-BatchSize n`** (capped RAM, see §8), **`RID < 1000` exclusion**, **identical NT hash required** (§5), live-DB guard (registry read), **secret-free** CSV log, accurate per account even if the write is interrupted. |
| `New-LabUsers.ps1` | Lab population: N accounts with a password (→ AES keys generated). `-StartAt` to parallelize. |

## 8. Performance and scaling

> These measurements **predate v4**. v4 keeps the same pipeline write but also indexes the target's hashes: time and memory have **not been measured again** at this scale. Treat them as an order of magnitude, and measure on your side with `-Limit`.

- **O(N²) trap (naive, one call per account).** Each write reopens and re-scans the whole target DB → N×M operations. Measured: **10,000 accounts ≈ 3 h** (and weeks at 500,000).
- **O(N) fix (pipeline).** The `-SamAccountName`, `-NTHash`, `-SupplementalCredentials` parameters accept **pipeline (ByPropertyName)** input: the whole batch in **one** call, target DB opened **once**. **Linear** write confirmed.
- **Measurements (lab, dedicated process):** **100,000 accounts ≈ 36 min, peak RAM ~1.5 GB**. Linear ⇒ **500,000 ≈ ~3 h** of offline compute.
- **RAM is the real limiting factor.** Pass 1 keeps the C accounts' `supplementalCredentials` in memory: **~13 KB/account** ⇒ **~7 GB peak at 500k without batching** (a non-starter on an 8 GB DC). *Method lesson: extrapolate from points of the **same shape** — a hasty 2-point extrapolation from distant points underestimated the slope by ~1.6×.*
- **`-BatchSize` fix: flush in batches during pass 1 → capped RAM.** Measured at 100k, `-BatchSize 50000`: peak **~0.9 GB** (vs ~1.5) for an **identical runtime**. At 500k ⇒ **~1 GB**, safe on any DC; negligible time overhead (a few extra target opens, amortized against read+write). **Recommendation: always `-BatchSize` (≈50k) at scale.** This is what makes the tool **portable** to modest-memory servers.

> **Honesty note:** these ~3 h are the irreducible cost of writing hundreds of thousands of secret blobs via DSInternals, for a **one-off** operation (a migration, not a recurring job). Compare it not to "instant", but to the alternatives: ADMT doesn't fix AES, and a mass reset touches **every** user. The side effects in §5 (password age and history) must be weighed in.

## 9. Making the keys effective in production (the hard part)

The tool writes into an **offline copy** (or a DC's live database, NTDS stopped). You do **not** swap a file into prod: you edit **one** DC and let **AD replication** propagate.

### 9.1 Procedure
1. **Tested backups.** DC protected by an **application-aware** backup (Veeam…) or, failing that, **Windows Server Backup (System State)** to a **T0 share** (`\\T0-BACKUP\SystemState`, see Appendix A): supported restore, which **avoids USN rollback** (new invocationID at boot). Check **VM-GenerationID** on any DC you would revert by snapshot.
2. Edit the DC **you can revert**, preferably **non-PDC**. The other DCs are protected by the replication block, and by their own backup.
3. **Freeze password changes** (warn the help desk, suspend synchronizations), note the time `$t0 = Get-Date`, then synchronize the DC: `repadmin /syncall <DC> /Ade`. Then `repadmin /options <DC> +DISABLE_OUTBOUND_REPL` → the DC **no longer pushes** its changes. ⚠️ While the flag is set, that DC **cannot be read** via `Get-ADReplAccount` → verify **offline (IFM)** or via **LDAP**.
4. `Stop-Service NTDS -Force`, then **snapshot WITHOUT memory** (cold revert → reliable VM-GenerationID).
5. NTDS still stopped: dry-run, read the summary → `Invoke-AesKeyReinjection -Execute` (`-BatchSize 50000` at scale) → `Start-Service NTDS` **+ restart the dependents** (KDC, DNS, DFSR…).
6. **Validate AES locally** (`Test-KerberosBind` then `Get-KerberosLogonVerdict` = `AES_PROUVE`, `Show-KeyState` offline).
   - ❌ broken → **revert snapshot**: the other DCs received nothing.
   - ✅ ok → check the other DCs **before** opening (box below), then step 7.
7. `repadmin /options <DC> -DISABLE_OUTBOUND_REPL` → `repadmin /syncall <DC> /APed` → `repadmin /replsummary` (aim for **0 failures**).
8. Verify on **another DC** that AES is served.
9. **After any revert:** check **SYSVOL/DFSR** (§9.3 pt 1).

> ⚠️ **Password changed on another DC during the operation.** It can be **overwritten** when replication is opened: at equal version numbers the most recent write wins, i.e. the injection, and the old password comes back (reproduced in the lab). The hash comparison cannot see it, because the edited DC did not receive that change. Hence the freeze in step 3, and this check on **every other DC** before step 7:
>
> ```powershell
> Get-ADUser -Filter { PasswordLastSet -gt $t0 } -Properties PasswordLastSet -Server <other-DC>
> ```
>
> If an account **also written by the injection** shows up: revert to the snapshot and start again with `-ExcludeSam <account>`, or plan a password reset for it after opening.

### 9.2 The three rollback layers
- **Snapshot** (revert **before** propagation) — hence step 4. *(Undoes the edit.)*
- **Restore** (Veeam / System State) — **disaster** net if the DB won't start. Not an "undo".
- **Roll forward** — only **secret attributes** are modified (no objects destroyed): reinject the correct keys or reset the affected accounts.

### 9.3 Watch-outs (found in the lab)
1. **DFSR/SYSVOL after a revert.** Transient errors (`1202`, `4614`) then **recovery** (`4604`). `dcdiag /test:DFSREvent` stays "failed" for ~24 h (sliding window) even when healthy → **check instead**: `SYSVOL` + `NETLOGON` shared (`net share`) **and** last DFSR event = `4604`.
2. **Reading keys after a DC comes back.** `Get-ADReplAccount` is **unstable for a few minutes** after a reboot (partial reads). And a DC with `DISABLE_OUTBOUND_REPL` **refuses** that read. → confirm integrity via **LDAP** (`Get-ADUser -Filter * | Measure-Object`) and salts via **offline IFM**.
3. **Built-in accounts (RID < 1000).** **Must be excluded** (the tool does it): atypical salt (host-name based), and you **never** replace the target's `Administrator`/break-glass/`krbtgt` with the source's — injecting a foreign `krbtgt` would break **all** of the domain's Kerberos.
4. **Inbound replication failing with `8524` (DNS) after a DC reboot.** A stale `…_msdcs` CNAME breaks the **inbound** leg (unrelated to the injection). **Fix:** on the affected DC, `ipconfig /registerdns ; nltest /dsregdns ; Restart-Service Netlogon`, then **force all NCs** (*Sites and Services* console → "Replicate Now", or `repadmin /syncall`). `replsummary` reflects the current state (aim for 0/5 both ways).

### 9.4 Validation trap — silent NTLM fallback
Testing the logon with a `DirectoryEntry` bind (or any *Negotiate*) is **misleading**: if Kerberos stumbles, SSPI **falls back to NTLM** using the NT hash — which the account still has — **without touching AES**, and `0x18` does **not** block NTLM. Symptom: a "successful" bind but **no 4768** (a 4776 instead). **Fix:** `Test-KerberosBind`, which forces `LdapConnection` with **`AuthType.Kerberos`** (no NTLM fallback possible).

### 9.5 Validation trap — the `0x12` that proves nothing
An account that has **only** RC4 also produces a `4768` with `TicketEncryptionType = 0x12` and an AES session key: the ticket is encrypted with the **`krbtgt`** key, not the account's. `klist` has the same flaw. And `msDS-SupportedEncryptionTypes = 0x18` set on a **user** does not prevent its RC4 pre-authentication; the **DC** policy is what blocks it.

**The proof** is the **`PreAuthEncryptionType`** field: `0x12` / `0x11` = the account's AES key was used, `0x17` = RC4. It is present on the tested build; if it is missing (Windows not up to date), `Get-KerberosLogonVerdict` answers `NON_CONCLUANT` instead of concluding. Also check `Status = 0x0`: a `4768` is logged on failure too. To see refusals, Kerberos auditing must be enabled for success **and failure** (command in [`../lab/README.en.md`](../lab/README.en.md)).

## 10. Irreducible population & self-healing

- **Population B (irreducible, see §3):** no AES key to copy → only a **password event** (sync / change / reset) fixes it. The audit **quantifies** this population (`SOURCE_NO_AES`) before you start.
- **Self-healing:** **machine** accounts (~30 d), **gMSA/dMSA** — no action, aside from an RC4 bridge for one cycle.

## 11. Global switch procedure (overview)

1. **Measure** → dry-run: populations **C**, **B** and **P**.
2. **RC4+AES bridge** (`msDS-SupportedEncryptionTypes = 0x3C`) on the affected population.
3. **Reinject** population C (offline / DC stopped, `-BatchSize` at scale, then reintroduction §9).
4. **Burn down** population B as passwords change over time.
5. **GO/NO-GO gate**: no active account without AES **and** no RC4 ticket observed (4769 etype `0x17`) nor RC4 pre-authentication (4768, `PreAuthEncryptionType = 0x17`) → switch to `0x18` + disable RC4 **on the DCs**.

## 12. Operational security (non-negotiable)

- `ntds.dit`, `SYSTEM` hives, IFM, System State backups, exports = **highest-tier secrets**: **Tier-0** handling, encrypted, isolated, logged, **destroyed** after use. One IFM copy = all of the domain's secrets.
- Replication reads (`Get-ADReplAccount`) raise the **same alerts as DCSync**: notify the SOC, scheduled window, dedicated traceable account. In a lab, prefer **offline** IFM reads (local admin on the DC is enough).
- **Never** write to a **mounted** database: offline / NTDS stopped only (guard in the injector).
- **Never** log a cleartext password; the tool's logs contain **no secret**.

## 13. Limits & recommendation

- **Microsoft-unsupported** method (direct `ntds.dit` edit). To be **rehearsed in a lab**, backed by a **tested restore** and a **security review** before any production use.
- Recommendation: handle population **C** by reinjection (transparent) **and** let population **B** resolve through the existing sync under an RC4 bridge, rather than a blanket reset. Decide go/no-go **on measurements**.

## 14. Prerequisites

- Windows Server, functional level **≥ 2008** (so AES keys exist in the source).
- **DSInternals** (PowerShell module, by M. Grafnetter), PowerShell 5.1.
- **Offline** access to a copy of the source database (IFM, restored System State, or snapshot) and to the target database to edit.
- An **isolated lab** to rehearse before any production use.

## 15. References

- [RFC 3962](https://www.rfc-editor.org/rfc/rfc3962) — AES Encryption for Kerberos 5 (PBKDF2 + DK derivation, 4096 iterations).
- Microsoft — AD Hardening Series: *Enforcing AES for Kerberos* (ADMT only syncs the NTLM hash; a reset generates the keys).
- [DSInternals](https://github.com/MichaelGrafnetter/DSInternals) (Grafnetter) — `Get-ADDBAccount` / `Get-ADReplAccount` / `Set-ADDBAccountPasswordHash` (ByPropertyName pipeline input) / `Set-SamAccountPasswordHash` / `Get-BootKey`.
- Microsoft — KDC RC4→AES hardening (recent Kerberos hardening).

## Appendix A — System State backup (Windows Server Backup)

A **supported** "disaster" net for a DC: a *System State* restore resets the invocationID at boot → **no USN rollback**. Especially useful for a DC that cannot be snapshotted.

```powershell
# Install the feature (once)
Install-WindowsFeature Windows-Server-Backup

# System State backup to a Tier-0 share
wbadmin start systemstatebackup -backupTarget:\\T0-BACKUP\SystemState -quiet

# Verify the backup
wbadmin get versions -backupTarget:\\T0-BACKUP\SystemState
```

Restore (if needed): boot the DC into **Directory Services Restore Mode (DSRM)**, then `wbadmin start systemstaterecovery …`. The target share **contains the domain's secrets** → **Tier-0 secret**: isolated, encrypted, access logged, destroyed after use.

---

*Author: **Ahsen Assika**. License: **MIT** (`LICENSE` file at the repo root). Provided "as is", without warranty; use at your own risk, in a lab first.*
