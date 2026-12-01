# Security

*🇫🇷 Version française : [`SECURITY.md`](SECURITY.md)*

## Nature of the tool
This tool performs a **defensive migration remediation**: it reinjects Kerberos AES keys **already present** in a source database in order to restore authentication for migrated accounts. It introduces no capability beyond what the public [DSInternals](https://github.com/MichaelGrafnetter/DSInternals) module already documents.

## Handling secrets (Tier-0)
Any copy of `ntds.dit`, of a `SYSTEM` hive, of IFM media or of a System State backup **contains all of the domain's secrets**. Treat these artifacts as **Tier-0**: **encrypted** storage, **isolated**, **audited** access, and **destruction after use**. Replication reads (`Get-ADReplAccount`) raise the **same alerts as DCSync**: notify your SOC and schedule a window.

## Responsible use
- **Never** on a **mounted** database (DC in service): offline / NTDS stopped only.
- **Never** in production without **tested backups** and a **security review** (PASSI audit or equivalent).
- **Rehearse in an isolated lab** before any production use.

## Reporting an issue
- **Vulnerability or security issue**: use **GitHub private vulnerability reporting** (the repository's *Security* tab → *Report a vulnerability*). The report is visible only to the maintainer; please do not open a public *issue* for this kind of problem.
- **Bug or question**: open an *issue*.
- In all cases, **no sensitive data**: no `ntds.dit` excerpt, hash, key, or real domain or account name.
