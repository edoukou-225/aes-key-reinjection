# Lab de rejeu — reproduire la méthode de A à Z

*🇬🇧 English version: [`README.en.md`](README.en.md)*

Montez deux forêts **isolées** de **noms différents** (test cross-realm) et reproduisez toute la chaîne, de la preuve 1 compte au cycle complet 2 DC.

> ⚠️ **Laboratoire isolé uniquement.** Jamais en production ni sur un réseau d'entreprise. Ces scripts promeuvent des contrôleurs de domaine et manipulent des secrets — à n'utiliser que sur des VMs jetables, réseau privé.

> 🐢 **VMs lentes ?** Si tout rame et « n'avance qu'en bougeant la souris », c'est Hyper-V/VBS qui prive VirtualBox de la virtualisation matérielle (défaut Windows 11). Correctif **réversible** dans [`TROUBLESHOOTING.md`](TROUBLESHOOTING.md).

## Topologie

- **1 VM** Windows Server → **DC source**, forêt `OLD.LOCAL`.
- **1 VM** Windows Server → **DC cible** (`DC1`), forêt `NEW.LOCAL`.
- *(optionnel)* **1 VM** de plus → **2e DC cible** (`DC2`) pour le cycle complet (réplication inter-sites).
- Les VMs s'appellent `OLDDC`, `NEWDC1`, `NEWDC2` dans les scripts ; la documentation dit aussi `DC1` / `DC2` pour les deux DC cibles.
- Réseau **privé/isolé** entre les VMs ; niveau fonctionnel **≥ 2008** (les scripts posent 2016).
- **Aucune relation d'approbation** n'est nécessaire (méthode *trustless*) : la source se lit par **IFM hors ligne**, ou en ligne avec `-Credential` du domaine source.

> **Ce qui a été testé.** Windows Server 2022 (build 20348.5870) sous **Hyper-V** : scripts `01` à `04`, `99`, et `00-Create-HyperV-Lab.ps1` jusqu'au démarrage de l'installeur. Le script **VirtualBox** (`.bat`) n'a **pas** été retesté depuis sa dernière modification ; en cas d'échec, suivre le montage manuel.

## Ordre d'exécution

| # | Script | Où |
|---|---|---|
| 0 | `00-Create-HyperV-Lab.ps1 -ISO '<chemin>\WindowsServer.iso'` **ou** `00-Create-VirtualBox-Lab.bat "<chemin>\WindowsServer.iso"` | **Hôte** Windows (admin pour Hyper-V) → crée les VMs. Pour la 3e VM (étape 3), Hyper-V : ajouter `-VMs OLDDC,NEWDC1,NEWDC2 -RAM 2048MB`. En cas d'échec : [montage manuel](TROUBLESHOOTING.md#montage-manuel-des-vms) |
| 0 bis | [Préparer chaque VM](#préparer-chaque-vm-étape-0-bis) | **Dans chaque VM**, avant toute promotion : nom, IP fixe, DSInternals, puis **débrancher la carte Internet** |
| 1 | `01-New-SourceForest.ps1` | VM source → forêt `OLD.LOCAL` (reboot) |
| 2 | `01-New-TargetForest.ps1` | VM cible → forêt `NEW.LOCAL` (reboot) |
| 3 | `02-Add-SecondTargetDC.ps1` *(option)* | 3e VM jointe à `NEW.LOCAL` → `DC2` (reboot) |
| 4 | `03-Populate-And-SimulateMigration.ps1 -Role Source` | DC source |
| 5 | `03-Populate-And-SimulateMigration.ps1 -Role Target` | DC cible (crée l'état `RC4_ONLY`) |
| 5 bis | `04-Build-Scenario.ps1 -Role Source` puis `-Role Target` *(option)* | DC source puis DC cible : scénario réaliste avec populations **C** (récupérable), **B** (irréductible) et **P** (mot de passe changé après la migration : ne doit **pas** être réinjectée) |
| 6 | Suivre [`../docs/METHOD.md`](../docs/METHOD.md) §6 → §9 | IFM, dry-run, injection, preuve logon AES, (option) cycle 2 DC |
| 99 | `99-Remove-HyperV-Lab.ps1` puis `-Execute` | **Hôte** (admin) → supprime les VMs du labo, leurs disques (checkpoints compris) et leurs dossiers. L'image parente d'un disque de différenciation n'est jamais supprimée. **Dry-run par défaut.** `-IncludeSwitches` retire aussi le switch `adlab`. Ensuite, l'étape 0 recrée un labo propre |

## Préparer chaque VM (étape 0 bis)

Dans un PowerShell administrateur de chaque VM, **avant** de la promouvoir :

1. **Nom** : `Rename-Computer OLDDC -Restart` (puis `NEWDC1`, `NEWDC2`).
2. **DSInternals**, tant que la carte Internet est branchée : `Install-Module DSInternals`.
3. **Retirer la carte Internet** (sur l'hôte Hyper-V : `Get-VMNetworkAdapter -VMName OLDDC | Where-Object SwitchName -ne 'adlab' | Remove-VMNetworkAdapter`). Le labo devient réellement isolé, et un DC à deux cartes enregistre ses deux adresses dans le DNS, ce qui perturbe la réplication.
4. **IP fixe** sur la carte `adlab`, masque 255.255.255.0, sans passerelle :

| VM | IP | Serveur DNS |
|---|---|---|
| `OLDDC` | 10.0.0.10 | 10.0.0.10 |
| `NEWDC1` | 10.0.0.20 | 10.0.0.20 |
| `NEWDC2` | 10.0.0.30 | 10.0.0.20 |

5. `NEWDC2` seulement, une fois `NEWDC1` promu : `Add-Computer -DomainName NEW.LOCAL -Restart`, puis ouvrir la session avec l'administrateur **du domaine** `NEW`.
6. Sur les DC cibles, une fois promus, auditer Kerberos en succès **et en échec** (par GUID, donc quelle que soit la langue) — sans cela, un refus ne laisse pas de trace :

```powershell
auditpol /set /subcategory:"{0CCE9242-69AE-11D9-BED3-505054503030}" /success:enable /failure:enable
```

> 🔑 **Mot de passe des comptes de labo.** Aucun mot de passe n'est écrit dans les scripts : `03`, `04` (et `New-LabUsers`) le **demandent au lancement** (saisie masquée). Saisissez **le même** côté source et côté cible, sinon les comptes sont classés `MdpDifferent` et rien n'est réinjecté. Côté cible, `04` demande aussi le **nouveau** mot de passe de la population P. Pour automatiser : `-Password` et `-NewPassword` acceptent un `SecureString`.

À la fin, vous disposez de **preuves anonymisées** (captures `Show-KeyState` `RC4_ONLY → AES_OK`, bilan d'injection, événement `4768` avec `PreAuthEncryptionType` `0x12`, `replsummary`) **non liées à aucun environnement réel** — de quoi documenter et illustrer la méthode.
