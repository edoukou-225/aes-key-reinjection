# Dépannage — lab VirtualBox lent

## Symptôme
VMs **extrêmement lentes** ; « ça n'avance que quand on bouge la souris ». Reproduit à l'identique sur plusieurs hôtes.

## Cause
VirtualBox n'obtient **pas la virtualisation matérielle native** (VT-x/AMD-V) parce qu'un **hyperviseur Windows est actif** sur l'hôte : **Hyper-V** et/ou **VBS** (*Virtualization-Based Security*, dont « Intégrité de la mémoire » / *Core Isolation*). Activé **par défaut sur Windows 11**. VirtualBox bascule alors en mode lent.

## Confirmer (lecture seule)
Invite de commandes **admin** sur l'hôte :
```
systeminfo | findstr /C:"Hyper-V"
```
« **Un hyperviseur a été détecté** » = cause confirmée. Autre indice : icône **tortue/escargot** en bas de la fenêtre de la VM (au lieu d'un « V »).

## Corriger — Option A (la plus sûre, recommandée) : entrée de démarrage dédiée
Ne change **rien** à ton démarrage habituel. Invite **admin** :
```
bcdedit /copy {current} /d "Windows (Lab sans Hyper-V)"
bcdedit /set {GUID_affiché} hypervisorlaunchtype off
```
Au prochain démarrage, choisis **« Windows (Lab sans Hyper-V) »** pour le lab. Sans hyperviseur lancé, VBS/HVCI n'est pas actif pour cette session → VirtualBox récupère VT-x. Ton entrée normale reste intacte.
**Revenir en arrière :** `bcdedit /delete {GUID}` (supprime juste l'entrée de lab).

## Corriger — Option B (globale, si tu préfères) : désactiver l'hyperviseur
```
bcdedit /set hypervisorlaunchtype off
```
+ désactiver « **Intégrité de la mémoire** » : Sécurité Windows → Sécurité de l'appareil → Isolation du noyau. **Redémarrer.**
**Revenir :** `bcdedit /set hypervisorlaunchtype auto` + réactiver l'intégrité de la mémoire.

## Réglages VM qui aident (VM éteinte)
```
VBoxManage modifyvm "OLDDC"  --ioapic on
VBoxManage modifyvm "NEWDC1" --ioapic on
```
+ **Additions invité** (souris/affichage fluides) + plan d'alimentation **Performances élevées** (`powercfg /setactive SCHEME_MIN`).

## Compromis à connaître
Tant que l'hyperviseur est désactivé (Option B, ou pendant que tu es dans l'entrée « Lab » de l'Option A) : **Hyper-V, WSL2, Docker Desktop (backend WSL2), Windows Sandbox et l'« Intégrité de la mémoire » sont inactifs**. C'est voulu (c'est ce qui rend VT-x à VirtualBox), **temporaire et réversible**. Si tu utilises Docker/WSL2 au quotidien, l'**Option A** est idéale : ton démarrage normal garde tout.

## Si c'est encore lent après coup (cause autre qu'Hyper-V)
- **Server Core** (sans interface graphique) pour les VMs → beaucoup plus léger ; les preuves sont des sorties PowerShell, parfaites en capture console.
- Une petite **VM cloud** (éval Windows Server) le temps du rejeu.
- Vérifier **VT-x/AMD-V activé dans le BIOS/UEFI** de l'hôte.
