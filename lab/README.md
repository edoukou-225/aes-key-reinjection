# Lab de rejeu — reproduire la méthode de A à Z

*🇬🇧 English version: [`README.en.md`](README.en.md)*

Montez deux forêts **isolées** de **noms différents** (test cross-realm) et reproduisez toute la chaîne, de la preuve 1 compte au cycle complet 2 DC.

> ⚠️ **Laboratoire isolé uniquement.** Jamais en production ni sur un réseau d'entreprise. Ces scripts promeuvent des contrôleurs de domaine et manipulent des secrets — à n'utiliser que sur des VMs jetables, réseau privé.

> 🐢 **VMs lentes ?** Si tout rame et « n'avance qu'en bougeant la souris », c'est Hyper-V/VBS qui prive VirtualBox de la virtualisation matérielle (défaut Windows 11). Correctif **réversible** dans [`TROUBLESHOOTING.md`](TROUBLESHOOTING.md).

## Topologie

- **1 VM** Windows Server → **DC source**, forêt `OLD.LOCAL`.
- **1 VM** Windows Server → **DC cible** (`DC1`), forêt `NEW.LOCAL`.
- *(optionnel)* **1 VM** de plus → **2e DC cible** (`DC2`) pour le cycle complet (réplication inter-sites).
- Réseau **privé/isolé** entre les VMs ; niveau fonctionnel **≥ 2008** (les scripts posent 2016).
- **Aucune relation d'approbation** n'est nécessaire (méthode *trustless*) : la source se lit par **IFM hors ligne**, ou en ligne avec `-Credential` du domaine source.

## Ordre d'exécution

| # | Script | Où |
|---|---|---|
| 0 | `00-Create-HyperV-Lab.ps1 -ISO '<chemin>\WindowsServer.iso'` **ou** `00-Create-VirtualBox-Lab.bat "<chemin>\WindowsServer.iso"` | **Hôte** Windows (admin pour Hyper-V) → crée les VMs. Pour la 3e VM (étape 3), Hyper-V : ajouter `-VMs OLDDC,NEWDC1,NEWDC2 -RAM 2048MB`. En cas d'échec : [montage manuel](TROUBLESHOOTING.md#montage-manuel-des-vms) |
| 1 | `01-New-SourceForest.ps1` | VM source → forêt `OLD.LOCAL` (reboot) |
| 2 | `01-New-TargetForest.ps1` | VM cible → forêt `NEW.LOCAL` (reboot) |
| 3 | `02-Add-SecondTargetDC.ps1` *(option)* | 3e VM jointe à `NEW.LOCAL` → `DC2` (reboot) |
| 4 | `03-Populate-And-SimulateMigration.ps1 -Role Source` | DC source |
| 5 | `03-Populate-And-SimulateMigration.ps1 -Role Target` | DC cible (crée l'état `RC4_ONLY`) |
| 5 bis | `04-Build-Scenario.ps1 -Role Source` puis `-Role Target` *(option)* | DC source puis DC cible : scénario réaliste avec populations **C** (récupérable) et **B** (irréductible) |
| 6 | Suivre [`../docs/METHOD.md`](../docs/METHOD.md) §6 → §9 | IFM, dry-run, injection, preuve logon AES, (option) cycle 2 DC |
| 99 | `99-Remove-HyperV-Lab.ps1` puis `-Execute` | **Hôte** (admin) → supprime les VMs du labo, leurs disques (checkpoints compris) et leurs dossiers. **Dry-run par défaut.** `-IncludeSwitches` retire aussi le switch `adlab`. Ensuite, l'étape 0 recrée un labo propre |

> 🔑 **Mot de passe des comptes de labo.** Aucun mot de passe n'est écrit dans les scripts : `03`, `04` (et `New-LabUsers`) le **demandent au lancement** (saisie masquée). Saisissez **le même** côté source et côté cible, sinon la preuve de logon échoue. Pour l'automatiser : `-Password (Read-Host -AsSecureString)`.

À la fin, vous disposez de **preuves anonymisées** (captures `Show-KeyState` `RC4_ONLY → AES_OK`, bilan d'injection, `klist` AES-256, event `4768` etype `0x12`, `replsummary`) **non liées à aucun environnement réel** — de quoi documenter et illustrer la méthode.
