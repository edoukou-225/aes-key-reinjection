# Dépannage du lab

*🇬🇧 English version: [`TROUBLESHOOTING.en.md`](TROUBLESHOOTING.en.md)*

- [Montage manuel des VMs](#montage-manuel-des-vms) — si `00-Create-*` échoue sur votre version d'hyperviseur.
- [Lab VirtualBox lent](#lab-virtualbox-lent) — VBS / Hyper-V actif sur l'hôte.

---

## Montage manuel des VMs

Référence de secours si les scripts `00-Create-*` coincent. Mêmes réglages que les scripts : 2 VMs `OLDDC` et `NEWDC1` (+ `NEWDC2` en option), 2560 Mo de RAM, 2 vCPU, disque 40 Go, une carte sur le réseau **interne isolé `adlab`**, une carte avec accès Internet.

### Hyper-V (Gestionnaire Hyper-V, en administrateur)
1. **Commutateur** : *Gestionnaire de commutateur virtuel* → **Interne** → nom `adlab`.
2. **Nouvelle VM** : **Génération 2**, mémoire 2560 Mo (**décocher la mémoire dynamique** : déconseillée pour un contrôleur de domaine), réseau `adlab`, nouveau disque 40 Go.
3. À l'étape *Options d'installation* : **Installer un système d'exploitation à partir d'un fichier image de démarrage** → sélectionner le **fichier `.iso`** (pas le dossier).
4. **Paramètres de la VM** :
   - *Processeur* : 2.
   - *Sécurité* : garder **Activer le démarrage sécurisé**, modèle « Microsoft Windows » (l'ISO Windows Server est signé).
   - *Microprogramme* : monter le **Lecteur DVD** en **premier** dans l'ordre de démarrage.
   - *Ajouter un matériel* → **Carte réseau** → `Default Switch` (Internet).
5. Démarrer, puis **appuyer tout de suite sur une touche** au message « Press any key to boot from CD or DVD » (sinon : *Action → Réinitialiser*).

Équivalent PowerShell pour une VM déjà créée sans ISO :
```powershell
Add-VMDvdDrive -VMName OLDDC -Path '<chemin>\WindowsServer.iso'
Set-VMFirmware -VMName OLDDC -FirstBootDevice (Get-VMDvdDrive -VMName OLDDC)
```

### VirtualBox
1. **Nouvelle** : nom `OLDDC`, image ISO = le **fichier `.iso`**, type *Windows Server 2022 (64-bit)*. Cocher **Ignorer l'installation sans surveillance** (*Skip Unattended Installation*).
2. Mémoire 2560 Mo, **2 processeurs**, disque 40 Go.
3. **Configuration** :
   - *Système* : **Lecteur optique** en premier dans l'ordre d'amorçage ; **I/O APIC** activé (obligatoire avec 2 CPU).
   - *Réseau* : Carte 1 = **Réseau interne** `adlab` ; Carte 2 = **NAT**.
   - *Stockage* : vérifier que l'ISO est bien sur le lecteur optique.
4. Répéter pour `NEWDC1` (et `NEWDC2`).

---

## Lab VirtualBox lent

### Symptôme
VMs **extrêmement lentes** ; « ça n'avance que quand on bouge la souris ». Reproduit à l'identique sur plusieurs hôtes.

### Cause
VirtualBox n'obtient **pas la virtualisation matérielle native** (VT-x/AMD-V) parce qu'un **hyperviseur Windows est actif** sur l'hôte : **Hyper-V** et/ou **VBS** (*Virtualization-Based Security*, dont « Intégrité de la mémoire » / *Core Isolation*). Activé **par défaut sur Windows 11**. VirtualBox bascule alors en mode lent.

### Confirmer (lecture seule)
Invite de commandes **admin** sur l'hôte :
```
systeminfo | findstr /C:"Hyper-V"
```
« **Un hyperviseur a été détecté** » = cause confirmée. Autre indice : icône **tortue/escargot** en bas de la fenêtre de la VM (au lieu d'un « V »).

### Corriger — Option A (la plus sûre, recommandée) : entrée de démarrage dédiée
Ne change **rien** à votre démarrage habituel. Invite **admin** :
```
bcdedit /copy {current} /d "Windows (Lab sans Hyper-V)"
bcdedit /set {GUID_affiché} hypervisorlaunchtype off
```
Au prochain démarrage, choisissez **« Windows (Lab sans Hyper-V) »** pour le lab. Sans hyperviseur lancé, VBS/HVCI n'est pas actif pour cette session → VirtualBox récupère VT-x. Votre entrée normale reste intacte.
**Revenir en arrière :** `bcdedit /delete {GUID}` (supprime juste l'entrée de lab).

### Corriger — Option B (globale, si vous préférez) : désactiver l'hyperviseur
```
bcdedit /set hypervisorlaunchtype off
```
+ désactiver « **Intégrité de la mémoire** » : Sécurité Windows → Sécurité de l'appareil → Isolation du noyau. **Redémarrer.**
**Revenir :** `bcdedit /set hypervisorlaunchtype auto` + réactiver l'intégrité de la mémoire.

### Réglages VM qui aident (VM éteinte)
```
VBoxManage modifyvm "OLDDC"  --ioapic on
VBoxManage modifyvm "NEWDC1" --ioapic on
```
+ **Additions invité** (souris/affichage fluides) + plan d'alimentation **Performances élevées** (`powercfg /setactive SCHEME_MIN`).

### Compromis à connaître
Tant que l'hyperviseur est désactivé (Option B, ou pendant que vous êtes dans l'entrée « Lab » de l'Option A) : **Hyper-V, WSL2, Docker Desktop (backend WSL2), Windows Sandbox et l'« Intégrité de la mémoire » sont inactifs**. C'est voulu (c'est ce qui rend VT-x à VirtualBox), **temporaire et réversible**. Si vous utilisez Docker/WSL2 au quotidien, l'**Option A** est idéale : votre démarrage normal conserve tout.

### Si c'est encore lent après coup (cause autre qu'Hyper-V)
- **Server Core** (sans interface graphique) pour les VMs → beaucoup plus léger ; les preuves sont des sorties PowerShell, parfaites en capture console.
- Une petite **VM cloud** (éval Windows Server) le temps du rejeu.
- Vérifier **VT-x/AMD-V activé dans le BIOS/UEFI** de l'hôte.
