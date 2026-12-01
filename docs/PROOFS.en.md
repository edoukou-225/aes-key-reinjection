# Reproduction evidence — neutral `OLD.LOCAL` / `NEW.LOCAL` lab

*🇫🇷 Version française : [`PROOFS.md`](PROOFS.md)*

The whole chain was **replayed in an isolated lab**, two forests with **different names** (cross-realm test), **with no link** to any real environment. This file maps each capture to what it demonstrates — useful for a reviewer, and as a list of figures to illustrate the method.

> Reproducible end to end: see [`../lab/README.en.md`](../lab/README.en.md) (VM setup, forests, scenario), then the steps below.

## Setting (populations)

The builder `lab/04-Build-Scenario.ps1` creates two populations, matched by `sAMAccountName` between the two domains:

- **Population C — recoverable** (`c*`): AES keys present in the source.
- **Population B — irreducible** (`b*`): **no** AES, even in the source (simulated dormant accounts) → nothing to copy.

On the **target** side, everything is brought to `RC4_ONLY` (the "ADMT-migrated" state).

## 1. Starting state

| Witness | Source (`OLD.LOCAL`) | Target (`NEW.LOCAL`) |
|---|---|---|
| `c0000001` (C) | `AES_OK`, salt `OLD.LOCALc0000001` | `RC4_ONLY` |
| `b0000001` (B) | `RC4_ONLY` (AES removed) | `RC4_ONLY` |

→ Demonstrates: the source **has** the AES keys for C; the target is in the broken "migrated" state; B has AES nowhere.

## 2. Offline reinjection (cross-realm), into a copy

```powershell
# $bkSrc / $bkTgt = Get-BootKey -SystemHiveFilePath '<...>\registry\SYSTEM' (see README)
Invoke-AesKeyReinjection -SourceDatabasePath '<IFM_SRC>\Active Directory\ntds.dit' -SourceBootKey $bkSrc `
                         -TargetDatabasePath '<COPY>\Active Directory\ntds.dit' -TargetBootKey $bkTgt -Execute
Show-KeyState -Sam c0000001 -DatabasePath '<COPY>\Active Directory\ntds.dit' -BootKeyHex $bkTgt
```
Result: `c0000001` → **`AES_OK`, salt `OLD.LOCALc0000001`** in a database whose realm is **`NEW.LOCAL`**.

→ Demonstrates: the **source-salted** AES key is valid in the renamed target, **offline, without reset**. CSV log **with no secret** (`"Sam","Scenario","Action","SourceHasAES"`).

## 3. Reintroduction on a live DC + real AES logon

```
# NTDS stopped -> injection into the live database -> NTDS restarted
Show-KeyState -Sam c0000001 -Server <DC>          # AES_OK / salt OLD.LOCAL
# PURE Kerberos bind (AuthType.Kerberos, 0x18), then read event 4768
```
Result: `RC4_ONLY → AES_OK`, then **`Bind KERBEROS PUR : OK`** and **event `4768`, etype `0x12` (AES256), Status `0x0`**, password **unchanged**.

→ Demonstrates: the live DC **actually serves AES**, pure Kerberos authentication (no NTLM fallback possible). This is what ADMT does not do.

## 4. Full cycle, 2 domain controllers

Injection summary (C+B scenario built with `04-Build-Scenario.ps1`, here **2,500** C accounts and **100** B accounts; script defaults: `-CountC 500 -CountB 100`):

```
C_Reinject       : 2500
B_PasswordEvent  : 100      <- population B, correctly IGNORED (b0000001..b0000100)
Exclus           : 3        <- Administrator, Guest, krbtgt (RID<1000)
SelfHealing      : 1        <- computer account
Err              : 0
```

**Decision gate** (replication **blocked** towards DC2):

| Witness | `DC1` (edited) | `DC2` (protected) |
|---|---|---|
| `c0000001` (C) | `AES_OK` / salt `OLD.LOCAL` | `RC4_ONLY` |
| `b0000001` (B) | `RC4_ONLY` | `RC4_ONLY` |

**After opening replication** (`repadmin /syncall`):

| Witness | `DC2` |
|---|---|
| `c0000001` (C) | **`AES_OK` / salt `OLD.LOCAL`** (replicated) |
| `b0000001` (B) | `RC4_ONLY` (irreducible, unchanged) |

→ Demonstrates: we edit **one** DC, protect the other, then **native replication** propagates AES to the whole domain — for population C only, population B remaining to be handled by a password event.

## 5. Operational detail observed (bonus)

On `repadmin /replsummary` right after the DC restart, the **inbound** leg briefly showed **`8524` (DNS lookup failure)**, then **cleared on its own** (0/5 on the next pass). Consistent with note §9.3 item 4 of [`METHOD.en.md`](METHOD.en.md): a momentarily stale `…_msdcs` CNAME, unrelated to the injection.

---

*All of this evidence comes from an `OLD.LOCAL`/`NEW.LOCAL` lab discarded after use. The `ntds.dit`/IFM copies, top-level secrets, were destroyed at the end of the test (Tier-0).*
