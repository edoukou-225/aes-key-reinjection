# Reproduction evidence — neutral `OLD.LOCAL` / `NEW.LOCAL` lab

*🇫🇷 Version française : [`PROOFS.md`](PROOFS.md)*

The whole chain was **replayed in an isolated lab**, two forests with **different names** (cross-realm test), **with no link** to any real environment. For each step, this file gives what was observed and what it demonstrates.

> Reproducible end to end: see [`../lab/README.en.md`](../lab/README.en.md) (VM setup, forests, scenario).

## Tested environment

| Item | Version |
|---|---|
| Domain controllers (3) | **Windows Server 2022 Standard Evaluation, 21H2, build 20348.5870**, Core installation, French |
| Functional level | Windows Server 2016 (`Windows2016Domain`), both forests |
| PowerShell | 5.1 |
| DSInternals | 7.2 |
| Hypervisor | Hyper-V (Windows 11 host), isolated internal network |
| Replay date | 10 and 11 December 2026, injector **v4** |

The VMs are named `OLDDC`, `NEWDC1` and `NEWDC2`; `NEWDC1` is the edited DC. For §4, a `NEW.LOCAL` member server, `CLIENT1` (same Windows version), acts as the client machine.

> The images on this page are **renderings of the lab's real text output** (colours added, path lines removed); no value was changed. The tool's output is in French: "avant" = before, "après" = after, "sel" = salt, "clés" = keys, "ignoré" = skipped, "réinjecté" = reinjected.

**Limits of this replay.** ADMT was not run: the "migrated" state is **simulated** by rewriting the NT hash alone (`Set-SamAccountPasswordHash`), which wipes the AES keys. No other Windows Server version was tested in this replay. **Rollback** (snapshot, System State restore) and scaling were not replayed in it either.

## Setting (populations)

`lab/04-Build-Scenario.ps1` creates three populations, matched by `sAMAccountName` between the two domains:

| Population | Accounts | Source (`OLD.LOCAL`) | Target (`NEW.LOCAL`) |
|---|---|---|---|
| **C** — recoverable (`c*`) | 500 | `AES_OK`, salt `OLD.LOCAL…` | `RC4_ONLY` |
| **B** — irreducible (`b*`) | 100 | `RC4_ONLY` | `RC4_ONLY` |
| **P** — password changed **after** the migration (`p*`) | 10 | `AES_OK`, **old** password | `AES_OK`, salt `NEW.LOCAL…`, **new** password |

## 1. Classification and offline reinjection (into a copy)

```powershell
# $bkSrc / $bkTgt = Get-BootKey -SystemHiveFilePath '<...>\registry\SYSTEM' (see README)
Invoke-AesKeyReinjection -SourceDatabasePath '<IFM_SRC>\Active Directory\ntds.dit' -SourceBootKey $bkSrc `
                         -TargetDatabasePath '<COPY>\Active Directory\ntds.dit' -TargetBootKey $bkTgt -Execute
```

```
C_Reinject (éligibles)         : 500
MdpDifferent (jamais écrits)   : 10     <- population P, untouched
DejaAES (rien à faire)         : 0
B_PasswordEvent (sans AES src) : 100    <- population B, nothing to copy
SelfHealing (machines)         : 1
Exclus                         : 3      <- Administrator, Guest, krbtgt (RID < 1000)
Absents de la cible            : 0
ÉCRITS dans la cible           : 500    <- written
```

- `c0000001` becomes **`AES_OK`, salt `OLD.LOCALc0000001`**, in a database whose realm is `NEW.LOCAL`.
- A second dry-run classifies the 500 accounts as **`DejaAES`** (already AES).
- `-BatchSize 100` gives the same result.

![Keys and salt of c0000001: source, target before, target after](images/3-cles.png)

→ Demonstrates: the source keys and salt are copied as-is, offline. That the KDC **accepts** them is proven in §3 and §4.

## 2. Password changed after the migration: skipped

Same target database, `p0000001`:

| | Injector v3 (before the fix) | Injector v4 |
|---|---|---|
| Classification | `C_Reinject` | `MdpDifferent` |
| Password after the run | **the old one**, put back by the injection | **the new one**, untouched |
| Salt after the run | `OLD.LOCALp0000001` | `NEW.LOCALp0000001` |

Real logons after the v4 injection, on `NEWDC1` then on `NEWDC2`: the **new** password is accepted with AES256, the **old** one is refused (`4771`, `0x18`).

→ Demonstrates: comparing the source and target NT hashes avoids putting an old password back.

## 3. Full cycle, 2 domain controllers

`NEWDC1` outbound replication blocked, NTDS stopped, injection into the real database, restart. Summary: **499 written, 0 errors**, 1 `DejaAES` (`c0000003`, handled alone just before by `Invoke-OfflineKeyCopy`), 10 `MdpDifferent`.

| Witness | `NEWDC1` (edited) | `NEWDC2` **before** opening | `NEWDC2` **after** opening |
|---|---|---|---|
| `c0000001` (C) | `AES_OK`, salt `OLD.LOCAL` | `RC4_ONLY` | **`AES_OK`, salt `OLD.LOCAL`** |
| `b0000001` (B) | `RC4_ONLY` | `RC4_ONLY` | `RC4_ONLY` |
| `p0000001` (P) | `AES_OK`, salt `NEW.LOCAL` | `AES_OK`, salt `NEW.LOCAL` | `AES_OK`, salt `NEW.LOCAL` |

`repadmin /replsummary` after opening: 0 failures out of 5, both ways.

**Logon of `c0000001`, password unchanged**, started on each DC itself, with pure Kerberos (`Test-KerberosBind`, no NTLM fallback): accepted by `NEWDC1`, then by `NEWDC2`, with `PreAuthEncryptionType = 0x12` (AES256).

→ Demonstrates: the `NEW.LOCAL` KDC does advertise the copied `OLD.LOCAL` salt, the unchanged password derives the right key, and native replication propagates it all.

## 4. A DC that refuses RC4: the failure, then the repair

Logons started from the member server `CLIENT1`, with freshly created accounts. Only the **DC** gets the "Configure encryption types allowed for Kerberos" policy limited to AES (`SupportedEncryptionTypes = 0x7FFFFFF8`). The client keeps its default configuration and **still advertises RC4**: the refusal therefore does come from the DC.

| Account | Default DC, before | AES-only DC, **before** injection | AES-only DC, **after** injection |
|---|---|---|---|
| `c0000001` (C) | accepted with **RC4** (`0x17`) | **refused**, `0xE` | **accepted with AES256** (`0x12`), password unchanged |
| `b0000001` (B) | accepted with **RC4** (`0x17`) | refused, `0xE` | refused, `0xE` |
| `c0000004`, skipped with `-ExcludeSam` | not tested | not tested | refused, `0xE` |
| `p0000001`, new password | not tested | accepted with AES256 | accepted with AES256 |
| `p0000001`, old password | not tested | not tested | refused, `0x18` |

![NEWDC1 4768 events for c0000001 and b0000001](images/1-evenements.png)

**Share access.** At 00:31:33, `c0000001` opens `\\NEWDC1.NEW.LOCAL\SYSVOL` from `CLIENT1`: `4768` with `0x12`, service ticket `4769`, then a type 3 `4624` logon with **Kerberos**. No NTLM event (`4776`) for this account.

**Before / after audit**, with `Compare-KerberosKeyState`: `LOST_AES` goes from **500 to 1**. The remaining account is `c0000004`, skipped on purpose. `OLDDC$` is the source DC, naturally absent from the target.

![Source / target comparison before and after the injection](images/4-comparaison.png)

![Injection log](images/2-journal.png)

→ Demonstrates: the targeted failure is real, it comes from the DC refusing RC4, and the injection repairs it on **the same account, the same DC and the same password**.

*Worth knowing:* the `DCSupportedEncryptionTypes` field of event 4768 still shows `0x1F` (RC4 included) on the AES-only DC. It cannot be used to check this policy.

## 5. Which field of event 4768 proves AES

Same fields, same account (`c0000001`, with `msDS-SupportedEncryptionTypes = 0x18`), before and after reinjection:

| Field | Before (`RC4_ONLY`) | After |
|---|---|---|
| `TicketEncryptionType` | **`0x12`** | `0x12` |
| `SessionKeyEncryptionType` | **`0x12`** | `0x12` |
| `AccountAvailableKeys` | `RC4` | `AES-SHA1, RC4` |
| `PreAuthEncryptionType` | **`0x17`** | **`0x12`** |

→ Demonstrates two things: a `0x12` ticket proves **nothing** about the account (it is encrypted with the `krbtgt` key), and `0x18` set on a user account does **not** block its RC4 pre-authentication. `Get-KerberosLogonVerdict` therefore relies on `PreAuthEncryptionType`.

## 6. Log accuracy

| Case | Injector v3 | Injector v4 |
|---|---|---|
| `-Limit 5` | reports 510 accounts reinjected | **5** `réinjecté` (written), 495 `non écrit` (not written); 5 recounted in the database |
| Read-only target database | reports "509 written" | **0 written**, 500 `non écrit (interrompu)`, error raised |

Log columns: `Sam, Scenario, Action, SourceHasAES, CiblePwdLastSet`. **No secret.**

## 7. Guards

- Database of a running DC, given as a **relative** path: refused.
- `Invoke-OfflineKeyCopy` on `p0000001` (different hash): refused, NTDS and its dependent services restarted.
- `Invoke-OfflineKeyCopy` on `krbtgt`: refused, without stopping NTDS.
- `Invoke-OfflineKeyCopy -WhatIf`: nothing is written.
- `-ExcludeSam c0000004`: the account is classified `Exclu` and stays without AES keys.

## 8. Two effects to know before production

**Side effects on every written account.** `pwdLastSet` becomes the injection date and the password history is reduced to the current password (2 entries → 1 on `c0000001`).

**A password changed on another DC during the operation is lost.** `c0000002` changes its password on `NEWDC2` at 22:10:37, while `NEWDC1` is stopped. The injection writes that account at 22:11:21. Once replication is opened, the most recent write wins: the **old** password works again, the **new** one is refused. The hash comparison cannot see it, since `NEWDC1` had not received the change. Searching `PasswordLastSet` on the other DC, before opening, does spot this account: see [`METHOD.en.md`](METHOD.en.md) §9.1.

---

*This lab's `ntds.dit`/IFM copies are top-level secrets (Tier-0): they never leave the VMs and are destroyed with them.*
