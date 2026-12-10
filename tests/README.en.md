# Tests

*🇫🇷 Version française : [`README.md`](README.md)*

## Logic tests (no AD)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-UnitTests.ps1
```

PowerShell 5.1 is enough: no module to install, no special rights. `DSInternals` is replaced by a fake in-memory module. Covered:

- **Classification**: `C_Reinject`, `MdpDifferent` (password differs), `DejaAES` (target already has AES), `B_PasswordEvent`, `SelfHealing`, `Exclu` (RID < 1000 on the source **or** target side, unreadable SID), `AbsentCible`.
- **Writing**: a password changed after the migration is left intact; a rerun classifies the written accounts as `DejaAES`.
- **Log**: accurate with `-Limit`, `-BatchSize`, and when writing is interrupted; no secret column.
- **Kerberos verdict**: XML fields, success / failure, latest attempt, exact account name.

These tests prove **nothing** about Kerberos or about real writes into `ntds.dit`.

## Real tests (lab)

The replay plan is in [`../lab/README.en.md`](../lab/README.en.md), the results in [`../docs/PROOFS.en.md`](../docs/PROOFS.en.md).
