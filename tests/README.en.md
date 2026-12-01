# Tests

*🇫🇷 Version française : [`README.md`](README.md)*

Pester tests to come. Priority areas (runnable in the lab, on IFM **copies**):

- **Dry-run classification**: a known data set produces the right `C / B / SelfHealing / Exclus / AbsentCible` counters.
- **`RID < 1000` exclusion**: `Administrator`, `Guest`, `krbtgt` are always skipped, even with AES in the source.
- **Live-database guard**: refuses to write if `NTDS` is running and the target is the live database.
- **Idempotence**: reinjecting twice into a copy gives the same state (source salt preserved).
- **Secret-free log**: the CSV contains no key or hash.
