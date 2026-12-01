# Tests

*🇬🇧 English version: [`README.en.md`](README.en.md)*

Tests Pester à venir. Pistes prioritaires (exécutables en labo, sur **copies** IFM) :

- **Classement dry-run** : un jeu connu produit les bons compteurs `C / B / SelfHealing / Exclus / AbsentCible`.
- **Exclusion `RID < 1000`** : `Administrateur`, `Invité`, `krbtgt` sont toujours écartés, même avec AES en source.
- **Garde-fou base vivante** : refus d'écrire si `NTDS` tourne et que la cible est la base live.
- **Idempotence** : réinjecter deux fois sur une copie donne le même état (sel source préservé).
- **Journal sans secret** : le CSV ne contient aucune clé ni hash.
