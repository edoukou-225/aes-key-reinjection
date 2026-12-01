# Contribuer

*🇬🇧 English version: [`CONTRIBUTING.en.md`](CONTRIBUTING.en.md)*

Merci de l'intérêt porté au projet. Quelques règles, vu la nature sensible de l'outil.

## Sécurité d'abord
- **Ne committez JAMAIS de données réelles** : pas de `ntds.dit`, de ruche `SYSTEM`/`SECURITY`/`SAM`, d'IFM, de sauvegarde System State, ni de CSV d'export contenant des comptes réels. Le `.gitignore` bloque les motifs courants — la vigilance reste la vôtre.
- Testez **uniquement en laboratoire isolé**, avec des comptes générés par `New-LabUsers.ps1` dans des domaines jetables (`OLD.LOCAL` / `NEW.LOCAL`).
- Aucune modification ne doit **affaiblir les garde-fous** : dry-run par défaut, refus d'écrire sur une base montée, exclusion `RID < 1000`, journaux **sans secret**.

## Qualité
- PowerShell 5.1 ; style cohérent avec l'existant (commentaires FR, phases en `Write-Host` colorés).
- Décrivez dans la PR : le **cas de test**, la **commande** et la **sortie observée en labo**.
- Tests Pester bienvenus dans `tests/`.

## Processus
1. Fork + branche descriptive.
2. PR claire : quoi / pourquoi / comment testé.
3. **Revue humaine obligatoire** avant merge (outil à haut risque) — pas de merge automatique.
