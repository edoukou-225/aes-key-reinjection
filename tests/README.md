# Tests

*🇬🇧 English version: [`README.en.md`](README.en.md)*

## Tests de logique (sans AD)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-UnitTests.ps1
```

PowerShell 5.1 suffit : ni module à installer, ni droits particuliers. `DSInternals` est remplacé par un faux module en mémoire. Sont vérifiés :

- **Classement** : `C_Reinject`, `MdpDifferent`, `DejaAES`, `B_PasswordEvent`, `SelfHealing`, `Exclu` (RID < 1000 côté source **ou** cible, SID illisible), `AbsentCible`.
- **Écriture** : un mot de passe changé après la migration reste intact ; une relance classe les comptes écrits en `DejaAES`.
- **Journal** : exact avec `-Limit`, `-BatchSize`, et si l'écriture s'interrompt ; aucune colonne secrète.
- **Verdict Kerberos** : lecture des champs XML, succès / échec, dernier essai, nom de compte exact.

Ces tests ne prouvent **rien** sur Kerberos ni sur l'écriture réelle dans `ntds.dit`.

## Tests réels (labo)

Le plan de rejeu est dans [`../lab/README.md`](../lab/README.md), les résultats dans [`../docs/PROOFS.md`](../docs/PROOFS.md).
