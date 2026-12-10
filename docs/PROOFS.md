# Preuves de reproduction — lab neutre `OLD.LOCAL` / `NEW.LOCAL`

*🇬🇧 English version: [`PROOFS.en.md`](PROOFS.en.md)*

Toute la chaîne a été **rejouée dans un laboratoire isolé**, deux forêts de **noms différents** (test cross-realm), **sans aucun lien** avec un environnement réel. Ce fichier donne, pour chaque étape, ce qui a été observé et ce que cela démontre.

> Reproductible de A à Z : voir [`../lab/README.md`](../lab/README.md) (montage des VMs, forêts, scénario).

## Environnement testé

| Élément | Version |
|---|---|
| Contrôleurs de domaine (3) | **Windows Server 2022 Standard Evaluation, 21H2, build 20348.5870**, installation Core, en français |
| Niveau fonctionnel | Windows Server 2016 (`Windows2016Domain`), les deux forêts |
| PowerShell | 5.1 |
| DSInternals | 7.2 |
| Hyperviseur | Hyper-V (hôte Windows 11), réseau interne isolé |
| Date du rejeu | 10 et 11 décembre 2026, injecteur **v4** |

Les VMs s'appellent `OLDDC`, `NEWDC1` et `NEWDC2` ; `NEWDC1` est le DC édité. Pour le §4, un serveur membre de `NEW.LOCAL`, `CLIENT1` (même version de Windows), joue le rôle du poste client.

> Les images de cette page sont la **mise en image des sorties texte réelles** du labo (couleurs ajoutées, lignes de chemin retirées) ; aucune valeur n'a été modifiée.

**Limites de ce rejeu.** ADMT n'a pas été exécuté : l'état « migré » est **simulé** en réécrivant le hash NT seul (`Set-SamAccountPasswordHash`), ce qui efface les clés AES. Aucune autre version de Windows Server n'a été testée lors de ce rejeu. Le **retour arrière** (snapshot, restauration System State) et le passage à l'échelle n'y ont pas été rejoués.

## Mise en situation (populations)

`lab/04-Build-Scenario.ps1` crée trois populations, appariées par `sAMAccountName` entre les deux domaines :

| Population | Comptes | Source (`OLD.LOCAL`) | Cible (`NEW.LOCAL`) |
|---|---|---|---|
| **C** — récupérable (`c*`) | 500 | `AES_OK`, sel `OLD.LOCAL…` | `RC4_ONLY` |
| **B** — irréductible (`b*`) | 100 | `RC4_ONLY` | `RC4_ONLY` |
| **P** — mot de passe changé **après** la migration (`p*`) | 10 | `AES_OK`, **ancien** mot de passe | `AES_OK`, sel `NEW.LOCAL…`, **nouveau** mot de passe |

## 1. Classement et réinjection hors ligne (dans une copie)

```powershell
# $bkSrc / $bkTgt = Get-BootKey -SystemHiveFilePath '<...>\registry\SYSTEM' (cf. README)
Invoke-AesKeyReinjection -SourceDatabasePath '<IFM_SRC>\Active Directory\ntds.dit' -SourceBootKey $bkSrc `
                         -TargetDatabasePath '<COPIE>\Active Directory\ntds.dit' -TargetBootKey $bkTgt -Execute
```

```
C_Reinject (éligibles)         : 500
MdpDifferent (jamais écrits)   : 10     <- population P, intacte
DejaAES (rien à faire)         : 0
B_PasswordEvent (sans AES src) : 100    <- population B, rien à copier
SelfHealing (machines)         : 1
Exclus                         : 3      <- Administrateur, Invité, krbtgt (RID < 1000)
Absents de la cible            : 0
ÉCRITS dans la cible           : 500
```

- `c0000001` passe en **`AES_OK`, sel `OLD.LOCALc0000001`**, dans une base dont le realm est `NEW.LOCAL`.
- Une relance en dry-run classe les 500 comptes en **`DejaAES`**.
- `-BatchSize 100` donne le même résultat.

![Clés et sel de c0000001 : source, cible avant, cible après](images/3-cles.png)

→ Démontre : les clés et le sel source sont recopiés tels quels, hors ligne. Que le KDC les **accepte** est prouvé aux §3 et §4.

## 2. Mot de passe changé après la migration : écarté

Même base cible, `p0000001` :

| | Injecteur v3 (avant correction) | Injecteur v4 |
|---|---|---|
| Classement | `C_Reinject` | `MdpDifferent` |
| Mot de passe après exécution | **l'ancien**, remis par l'injection | **le nouveau**, intact |
| Sel après exécution | `OLD.LOCALp0000001` | `NEW.LOCALp0000001` |

Connexions réelles après l'injection v4, sur `NEWDC1` puis sur `NEWDC2` : le **nouveau** mot de passe est accepté en AES256, l'**ancien** est refusé (`4771`, `0x18`).

→ Démontre : comparer les hash NT source et cible évite de remettre un ancien mot de passe.

## 3. Cycle complet, 2 contrôleurs de domaine

Réplication sortante de `NEWDC1` bloquée, NTDS arrêté, injection dans la base réelle, redémarrage. Bilan : **499 écrits, 0 erreur**, 1 `DejaAES` (`c0000003`, traité juste avant seul par `Invoke-OfflineKeyCopy`), 10 `MdpDifferent`.

| Témoin | `NEWDC1` (édité) | `NEWDC2` **avant** ouverture | `NEWDC2` **après** ouverture |
|---|---|---|---|
| `c0000001` (C) | `AES_OK`, sel `OLD.LOCAL` | `RC4_ONLY` | **`AES_OK`, sel `OLD.LOCAL`** |
| `b0000001` (B) | `RC4_ONLY` | `RC4_ONLY` | `RC4_ONLY` |
| `p0000001` (P) | `AES_OK`, sel `NEW.LOCAL` | `AES_OK`, sel `NEW.LOCAL` | `AES_OK`, sel `NEW.LOCAL` |

`repadmin /replsummary` après ouverture : 0 échec sur 5, dans les deux sens.

**Connexion de `c0000001`, mot de passe inchangé**, lancée sur chaque DC lui-même, en Kerberos pur (`Test-KerberosBind`, aucun repli NTLM) : acceptée par `NEWDC1`, puis par `NEWDC2`, avec `PreAuthEncryptionType = 0x12` (AES256).

→ Démontre : le KDC de `NEW.LOCAL` annonce bien le sel `OLD.LOCAL` recopié, le mot de passe inchangé dérive la bonne clé, et la réplication native propage le tout.

## 4. DC qui refuse RC4 : la panne, puis la réparation

Connexions lancées depuis le serveur membre `CLIENT1`, comptes recréés à neuf. Seul le **DC** reçoit la stratégie « Configurer les types de chiffrement autorisés pour Kerberos » limitée à AES (`SupportedEncryptionTypes = 0x7FFFFFF8`). Le client garde sa configuration par défaut et **annonce toujours RC4** : le refus vient donc bien du DC.

| Compte | DC par défaut, avant | DC en AES seul, **avant** injection | DC en AES seul, **après** injection |
|---|---|---|---|
| `c0000001` (C) | accepté en **RC4** (`0x17`) | **refusé**, `0xE` | **accepté en AES256** (`0x12`), mot de passe inchangé |
| `b0000001` (B) | accepté en **RC4** (`0x17`) | refusé, `0xE` | refusé, `0xE` |
| `c0000004`, écarté par `-ExcludeSam` | non testé | non testé | refusé, `0xE` |
| `p0000001`, nouveau mot de passe | non testé | accepté en AES256 | accepté en AES256 |
| `p0000001`, ancien mot de passe | non testé | non testé | refusé, `0x18` |

![Événements 4768 de NEWDC1 pour c0000001 et b0000001](images/1-evenements.png)

**Accès à un partage.** À 00:31:33, `c0000001` ouvre `\\NEWDC1.NEW.LOCAL\SYSVOL` depuis `CLIENT1` : `4768` en `0x12`, ticket de service `4769`, puis ouverture de session `4624` de type 3 en **Kerberos**. Aucun événement NTLM (`4776`) pour ce compte.

**Audit avant / après**, avec `Compare-KerberosKeyState` : `LOST_AES` passe de **500 à 1**. Le compte restant est `c0000004`, écarté exprès. `OLDDC$` est le DC source, normalement absent de la cible.

![Comparaison source / cible avant et après injection](images/4-comparaison.png)

![Journal de l'injection](images/2-journal.png)

→ Démontre : la panne visée est réelle, elle vient du refus de RC4 par le DC, et l'injection la répare sur **le même compte, le même DC et le même mot de passe**.

*À savoir :* le champ `DCSupportedEncryptionTypes` de l'événement 4768 affiche encore `0x1F` (RC4 compris) sur le DC en AES seul. Il ne permet pas de vérifier cette stratégie.

## 5. Quel champ de l'événement 4768 prouve l'AES

Mêmes champs, même compte (`c0000001`, en `msDS-SupportedEncryptionTypes = 0x18`), avant et après réinjection :

| Champ | Avant (`RC4_ONLY`) | Après |
|---|---|---|
| `TicketEncryptionType` | **`0x12`** | `0x12` |
| `SessionKeyEncryptionType` | **`0x12`** | `0x12` |
| `AccountAvailableKeys` | `RC4` | `AES-SHA1, RC4` |
| `PreAuthEncryptionType` | **`0x17`** | **`0x12`** |

→ Démontre deux choses : le ticket en `0x12` ne prouve **rien** sur le compte (il est chiffré avec la clé de `krbtgt`), et `0x18` posé sur un compte utilisateur **ne bloque pas** sa pré-authentification RC4. `Get-KerberosLogonVerdict` se fonde donc sur `PreAuthEncryptionType`.

## 6. Exactitude du journal

| Cas | Injecteur v3 | Injecteur v4 |
|---|---|---|
| `-Limit 5` | annonce 510 comptes réinjectés | **5** `réinjecté`, 495 `non écrit` ; 5 recomptés dans la base |
| Base cible en lecture seule | annonce « 509 écrits » | **0 écrit**, 500 `non écrit (interrompu)`, erreur remontée |

Colonnes du journal : `Sam, Scenario, Action, SourceHasAES, CiblePwdLastSet`. **Aucun secret.**

## 7. Garde-fous

- Base d'un DC en service, donnée par un chemin **relatif** : refus.
- `Invoke-OfflineKeyCopy` sur `p0000001` (hash différent) : refus, NTDS et ses services dépendants redémarrés.
- `Invoke-OfflineKeyCopy` sur `krbtgt` : refus, sans arrêt de NTDS.
- `Invoke-OfflineKeyCopy -WhatIf` : rien n'est écrit.
- `-ExcludeSam c0000004` : le compte est classé `Exclu` et reste sans clé AES.

## 8. Deux effets à connaître avant la production

**Effets de bord sur chaque compte écrit.** `pwdLastSet` passe à la date de l'injection et l'historique des mots de passe est réduit au mot de passe courant (2 entrées → 1 sur `c0000001`).

**Mot de passe changé sur un autre DC pendant l'opération : il est perdu.** `c0000002` change de mot de passe sur `NEWDC2` à 22:10:37, pendant l'arrêt de `NEWDC1`. L'injection écrit ce compte à 22:11:21. Après ouverture de la réplication, la version la plus récente l'emporte : l'**ancien** mot de passe remarche, le **nouveau** est refusé. La comparaison des hash ne peut pas le voir, puisque `NEWDC1` n'avait pas reçu le changement. La recherche par `PasswordLastSet` sur l'autre DC, avant ouverture, repère bien ce compte : voir [`METHOD.md`](METHOD.md) §9.1.

---

*Les copies `ntds.dit`/IFM de ce labo sont des secrets de plus haut niveau (Tier-0) : elles ne quittent pas les VMs et sont détruites avec elles.*
