# AES Key Reinjection — restaurer Kerberos AES après une migration AD

*🇬🇧 English version: [`README.en.md`](README.en.md)*

Redonne leurs **clés Kerberos AES** aux comptes qui n'ont plus que leur hash NT (RC4) alors qu'une **copie source** de l'annuaire contient encore ces clés — **sans réinitialiser les mots de passe ni solliciter les utilisateurs**, y compris en cas de **renommage de domaine**. Cas archétypal : une migration **ADMT/PES** ; mais la méthode vaut pour tout outil qui ne transporte que le hash NT, et plus largement dès que des comptes ont perdu leur AES qu'une source détient encore.

> ⚠️ **Opération non supportée par Microsoft, à haut risque.** Elle édite `ntds.dit` hors ligne et manipule des secrets de domaine. Réservée à des administrateurs AD avertis, en fenêtre de maintenance, adossée à des **sauvegardes testées** et à un **avis sécurité**. **Testez d'abord en laboratoire isolé.** Toute copie de `ntds.dit` / `SYSTEM` / IFM = **tous les secrets du domaine** → **Tier-0**.

## Pourquoi

Un outil comme ADMT ne transporte que le hash NT ; les clés AES ne sont pas copiées. Dès que les contrôleurs de domaine refusent RC4, les comptes concernés ne peuvent plus s'authentifier en Kerberos. Mais **les clés AES existent déjà dans la base source** (générées à chaque changement de mot de passe depuis le niveau fonctionnel 2008) — il suffit de les **réinjecter hors ligne, sel d'origine préservé**. On ne « convertit » pas un hash NT en AES (impossible) : on recopie des clés qui existent déjà.

→ **Méthode complète : [`docs/METHOD.md`](docs/METHOD.md)** — le « pourquoi » cryptographique, le point du renommage/sel, la mise en production (édition d'un DC + réplication), le rollback, la sécurité.

## Contenu

| Chemin | Rôle |
|---|---|
| `src/Invoke-AesKeyReinjection.ps1` | Injecteur de masse (dry-run par défaut, `-BatchSize`, exclusion RID<1000, garde-fou anti-base-vivante). N'écrit que si le mot de passe n'a **pas changé** depuis la migration. |
| `src/Measure-KerberosKeyState.ps1` | Audit : qui a besoin d'AES — **population C** (récupérable) vs **B** (irréductible). |
| `src/Test-KerberosAesCrossRealm.ps1` | Preuve sur 1 compte + verdict de logon Kerberos. |
| `src/New-LabUsers.ps1` | Peuplement de laboratoire (`-StartAt` pour paralléliser). |
| `docs/` | Méthode détaillée, preuves de labo (`PROOFS.md`) + annexes pratiques. |
| `tests/` | Tests de logique, sans Active Directory. |
| `lab/` | Laboratoire de rejeu : création des VMs (Hyper-V / VirtualBox), forêts `OLD.LOCAL` / `NEW.LOCAL`, scénario de test — voir [`lab/README.md`](lab/README.md). |

## Testé sur

Windows Server **2022** (build 20348.5870), DSInternals 7.2, PowerShell 5.1, deux forêts, un cycle à deux DC cibles et une connexion depuis un poste membre. Résultats détaillés et limites : [`docs/PROOFS.md`](docs/PROOFS.md). Les autres versions de Windows Server n'ont pas été testées lors de ce rejeu.

## Prérequis

- Windows Server, niveau fonctionnel **≥ 2008** ; PowerShell 5.1.
- Module **[DSInternals](https://github.com/MichaelGrafnetter/DSInternals)**.
- Accès **hors ligne** à une copie de la base source (IFM / System State restauré / snapshot) et à la base cible.
- Un **laboratoire isolé** (domaines jetables `OLD.LOCAL` / `NEW.LOCAL`).

## Démarrage rapide (en laboratoire)

```powershell
Import-Module DSInternals
. .\src\Invoke-AesKeyReinjection.ps1

$bkSrc = Get-BootKey -SystemHiveFilePath '<IFM_SRC>\registry\SYSTEM'
$bkTgt = Get-BootKey -SystemHiveFilePath '<COPIE_CIBLE>\registry\SYSTEM'

# 1) DRY-RUN : classe les comptes (récupérables / sans AES source / mot de passe changé), n'écrit RIEN
Invoke-AesKeyReinjection -SourceDatabasePath '<IFM_SRC>\Active Directory\ntds.dit' -SourceBootKey $bkSrc `
                         -TargetDatabasePath '<COPIE_CIBLE>\Active Directory\ntds.dit' -TargetBootKey $bkTgt

# 2) Écriture bornée (test de temps)
Invoke-AesKeyReinjection ... -Execute -Limit 1000

# 3) À l'échelle : RAM plafonnée
Invoke-AesKeyReinjection ... -Execute -BatchSize 50000
```

La **mise en production** (édition d'un DC vivant, ouverture de réplication, rollback) est décrite pas à pas dans [`docs/METHOD.md`](docs/METHOD.md) §9. **Ne jamais** écrire sur une base montée : hors ligne / NTDS arrêté uniquement.

## Sécurité

Voir [`SECURITY.md`](SECURITY.md). En deux mots : artefacts = **Tier-0**, labo d'abord, sauvegardes testées, jamais de données réelles dans le dépôt.

## Licence

**MIT** © 2026 Ahsen Assika — voir [`LICENSE`](LICENSE). Fourni « en l'état », sans garantie ; usage à vos propres risques.

---

*Note de transparence : rédigé avec l'aide d'un assistant IA (Claude). Le travail de labo, les tests et la validation du code sont les miens, et j'ai relu et vérifié l'ensemble.*
