# AES Key Reinjection — restore Kerberos AES after an AD migration

*🇫🇷 Version française : [`README.md`](README.md)*

Gives back their **AES Kerberos keys** to accounts left with only their NT hash (RC4) while a **source copy** of the directory still holds those keys — **without resetting passwords or involving users**, even when the domain is **renamed**. The archetypal case is an **ADMT/PES** migration, but the method applies to any tool that carries only the NT hash, and more broadly whenever accounts have lost AES keys that a source still holds.

> ⚠️ **Microsoft-unsupported, high-risk operation.** It edits `ntds.dit` offline and handles domain secrets. For experienced AD administrators only, in a maintenance window, backed by **tested backups** and a **security review**. **Test in an isolated lab first.** Any copy of `ntds.dit` / `SYSTEM` / IFM = all of the domain's secrets → **Tier-0**.

## Why

A tool like ADMT only carries the NT hash; AES keys aren't copied. Once the domain controllers refuse RC4, the affected accounts can no longer authenticate with Kerberos. But **the AES keys already exist in the source database** (generated at every password change since DFL 2008) — you just **reinject them offline, original salt preserved**. You don't "convert" an NT hash to AES (impossible): you re-copy keys that already exist.

→ **Full method: [`docs/METHOD.en.md`](docs/METHOD.en.md)** — the cryptographic "why", the rename/salt point, production rollout (editing a DC + replication), rollback, and security.

## Contents

| Path | Role |
|---|---|
| `src/Invoke-AesKeyReinjection.ps1` | Bulk injector (dry-run by default, `-BatchSize`, RID<1000 exclusion, live-DB guard). Writes only if the password has **not changed** since the migration. |
| `src/Measure-KerberosKeyState.ps1` | Audit: who needs AES — **population C** (recoverable) vs **B** (irreducible). |
| `src/Test-KerberosAesCrossRealm.ps1` | Single-account proof + Kerberos logon verdict. |
| `src/New-LabUsers.ps1` | Lab population (`-StartAt` to parallelize). |
| `docs/` | Detailed method, lab evidence (`PROOFS.en.md`) + practical appendices. |
| `tests/` | Logic tests, no Active Directory needed. |
| `lab/` | Replay lab: VM creation (Hyper-V / VirtualBox), `OLD.LOCAL` / `NEW.LOCAL` forests, test scenario — see [`lab/README.en.md`](lab/README.en.md). |

## Tested on

Windows Server **2022** (build 20348.5870), DSInternals 7.2, PowerShell 5.1, two forests, a cycle with two target DCs and a logon from a member machine. Detailed results and limits: [`docs/PROOFS.en.md`](docs/PROOFS.en.md). Other Windows Server versions were not tested in this replay.

## Prerequisites

- Windows Server, functional level **≥ 2008**; PowerShell 5.1.
- **[DSInternals](https://github.com/MichaelGrafnetter/DSInternals)** module.
- **Offline** access to a copy of the source database (IFM / restored System State / snapshot) and to the target database.
- An **isolated lab** (throwaway `OLD.LOCAL` / `NEW.LOCAL` domains).

## Quick start (in a lab)

```powershell
Import-Module DSInternals
. .\src\Invoke-AesKeyReinjection.ps1

$bkSrc = Get-BootKey -SystemHiveFilePath '<IFM_SRC>\registry\SYSTEM'
$bkTgt = Get-BootKey -SystemHiveFilePath '<TARGET_COPY>\registry\SYSTEM'

# 1) DRY-RUN: classify accounts (recoverable / no AES in source / password changed), writes NOTHING
Invoke-AesKeyReinjection -SourceDatabasePath '<IFM_SRC>\Active Directory\ntds.dit' -SourceBootKey $bkSrc `
                         -TargetDatabasePath '<TARGET_COPY>\Active Directory\ntds.dit' -TargetBootKey $bkTgt

# 2) Bounded write (timing test)
Invoke-AesKeyReinjection ... -Execute -Limit 1000

# 3) At scale: capped RAM
Invoke-AesKeyReinjection ... -Execute -BatchSize 50000
```

**Production rollout** (editing a live DC, opening replication, rollback) is described step by step in [`docs/METHOD.en.md`](docs/METHOD.en.md) §9. **Never** write to a mounted database: offline / NTDS stopped only.

## Security

See [`SECURITY.en.md`](SECURITY.en.md). In short: artifacts = **Tier-0**, lab first, tested backups, never commit real data.

## License

**MIT** © 2026 Ahsen Assika — see [`LICENSE`](LICENSE). Provided "as is", without warranty; use at your own risk.

---

*Transparency note: written with the help of an AI assistant (Claude). The lab work, tests and results are mine, and I reviewed and checked the content.*
