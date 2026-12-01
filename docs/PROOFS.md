# Preuves de reproduction — lab neutre `OLD.LOCAL` / `NEW.LOCAL`

*🇬🇧 English version: [`PROOFS.en.md`](PROOFS.en.md)*

Toute la chaîne a été **rejouée dans un laboratoire isolé**, deux forêts de **noms différents** (test cross-realm), **sans aucun lien** avec un environnement réel. Ce fichier associe chaque capture à ce qu'elle démontre — utile pour un relecteur, et comme liste de figures pour illustrer la méthode.

> Reproductible de A à Z : voir [`../lab/README.md`](../lab/README.md) (montage des VMs, forêts, scénario) puis les étapes ci-dessous.

## Mise en situation (populations)

Le constructeur `lab/04-Build-Scenario.ps1` crée deux populations, appariées par `sAMAccountName` entre les deux domaines :

- **Population C — récupérable** (`c*`) : clés AES présentes dans la source.
- **Population B — irréductible** (`b*`) : **pas** d'AES, même dans la source (comptes dormants simulés) → rien à copier.

Côté **cible**, tout est ramené à `RC4_ONLY` (état « migré ADMT »).

## 1. État de départ

| Témoin | Source (`OLD.LOCAL`) | Cible (`NEW.LOCAL`) |
|---|---|---|
| `c0000001` (C) | `AES_OK`, sel `OLD.LOCALc0000001` | `RC4_ONLY` |
| `b0000001` (B) | `RC4_ONLY` (privé d'AES) | `RC4_ONLY` |

→ Démontre : la source **a** les clés AES pour C ; la cible est dans l'état cassé « migré » ; B n'a d'AES nulle part.

## 2. Réinjection hors ligne (cross-realm), dans une copie

```powershell
# $bkSrc / $bkTgt = Get-BootKey -SystemHiveFilePath '<...>\registry\SYSTEM' (cf. README)
Invoke-AesKeyReinjection -SourceDatabasePath '<IFM_SRC>\Active Directory\ntds.dit' -SourceBootKey $bkSrc `
                         -TargetDatabasePath '<COPIE>\Active Directory\ntds.dit' -TargetBootKey $bkTgt -Execute
Show-KeyState -Sam c0000001 -DatabasePath '<COPIE>\Active Directory\ntds.dit' -BootKeyHex $bkTgt
```
Résultat : `c0000001` → **`AES_OK`, sel `OLD.LOCALc0000001`** dans une base au realm **`NEW.LOCAL`**.

→ Démontre : la clé AES **salée source** est valide dans la cible renommée, **hors ligne, sans reset**. Journal CSV **sans secret** (`"Sam","Scenario","Action","SourceHasAES"`).

## 3. Réintroduction sur un DC vivant + logon AES réel

```
# NTDS arrêté -> injection dans la base vivante -> NTDS redémarré
Show-KeyState -Sam c0000001 -Server <DC>          # AES_OK / sel OLD.LOCAL
# bind Kerberos PUR (AuthType.Kerberos, 0x18) puis lecture du 4768
```
Résultat : `RC4_ONLY → AES_OK`, puis **`Bind KERBEROS PUR : OK`** et **événement `4768`, etype `0x12` (AES256), Status `0x0`**, mot de passe **inchangé**.

→ Démontre : le DC vivant **sert réellement l'AES**, authentification Kerberos pure (aucun repli NTLM possible). C'est ce qu'ADMT ne fait pas.

## 4. Cycle complet, 2 contrôleurs de domaine

Bilan d'injection (scénario C+B construit avec `04-Build-Scenario.ps1`, ici **2 500** comptes C et **100** comptes B ; valeurs par défaut du script : `-CountC 500 -CountB 100`) :

```
C_Reinject       : 2500
B_PasswordEvent  : 100      <- population B, correctement IGNORÉE (b0000001..b0000100)
Exclus           : 3        <- Administrateur, Invité, krbtgt (RID<1000)
SelfHealing      : 1        <- compte machine
Err              : 0
```

**Porte de décision** (réplication **bloquée** vers DC2) :

| Témoin | `DC1` (édité) | `DC2` (protégé) |
|---|---|---|
| `c0000001` (C) | `AES_OK` / sel `OLD.LOCAL` | `RC4_ONLY` |
| `b0000001` (B) | `RC4_ONLY` | `RC4_ONLY` |

**Après ouverture de la réplication** (`repadmin /syncall`) :

| Témoin | `DC2` |
|---|---|
| `c0000001` (C) | **`AES_OK` / sel `OLD.LOCAL`** (répliqué) |
| `b0000001` (B) | `RC4_ONLY` (irréductible, inchangé) |

→ Démontre : on édite **un** DC, on protège l'autre, puis la **réplication native** propage l'AES à tout le domaine — pour la population C uniquement, la population B restant à traiter par un événement mot de passe.

## 5. Détail d'exploitation observé (bonus)

Au `repadmin /replsummary` juste après le redémarrage de DC, la jambe **entrante** a brièvement affiché **`8524` (DNS lookup failure)**, puis **s'est résorbée seule** (0/5 au passage suivant). Conforme à la note §9.3 pt 4 de [`METHOD.md`](METHOD.md) : un CNAME `…_msdcs` momentanément périmé, sans rapport avec l'injection.

---

*Toutes ces preuves proviennent d'un lab `OLD.LOCAL`/`NEW.LOCAL` jeté après usage. Les copies `ntds.dit`/IFM, secrets de plus haut niveau, ont été détruites en fin de test (Tier-0).*
