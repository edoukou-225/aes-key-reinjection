# Migration AD : restaurer les clés Kerberos AES des comptes migrés — sans reset, cross-realm

*🇬🇧 English version: [`METHOD.en.md`](METHOD.en.md)*

> **Version publique / anonymisée.** Méthode et outillage pour redonner des clés Kerberos **AES** à des comptes qui n'ont plus que leur hash NT (RC4) après une migration, **sans réinitialiser les mots de passe ni solliciter les utilisateurs**, y compris quand le domaine est **renommé**. Validé en laboratoire ; **non supporté par Microsoft** (voir avertissements).

> ✅ **Reproduit intégralement** dans un lab neutre `OLD.LOCAL` / `NEW.LOCAL` (de la preuve 1 compte au cycle 2 DC, sous Windows Server 2022) — voir [`PROOFS.md`](PROOFS.md) et [`../lab/README.md`](../lab/README.md).

> ⚠️ **À lire avant tout.** Cette méthode édite la base `ntds.dit` hors ligne et manipule des secrets de domaine. Elle est **non supportée par Microsoft**, à **haut risque**, et réservée à des administrateurs AD avertis, en **fenêtre de maintenance**, **adossée à des sauvegardes testées** et à un avis sécurité (audit PASSI ou équivalent). Toute copie de `ntds.dit` / ruche `SYSTEM` / IFM = **l'intégralité des secrets du domaine** → traitement **Tier-0** obligatoire. Testez d'abord en laboratoire isolé.

## Glossaire express

- **AES / RC4** — algorithmes de chiffrement des clés Kerberos. AES (etypes 17/18) = moderne et sûr ; RC4 (etype 23) = ancien, à désactiver.
- **Hash NT** — empreinte du mot de passe, base de la clé RC4. C'est ce qu'ADMT copie lors d'une migration.
- **etype** — identifiant du type de chiffrement d'un ticket / d'une clé Kerberos (`0x12` = AES256, `0x11` = AES128, `0x17` = RC4).
- **Sel (salt)** — chaîne mélangée au mot de passe pour dériver la clé AES : `REALM (en MAJUSCULES) + nom du compte`.
- **Realm** — nom DNS du domaine en MAJUSCULES, tel que Kerberos le voit.
- **NTDS / `ntds.dit`** — la base de données Active Directory (elle contient les secrets).
- **IFM** — *Install From Media* : une copie cohérente **hors ligne** de `ntds.dit` + ruche `SYSTEM`.
- **KDC** — le service Kerberos du contrôleur de domaine qui émet les tickets.
- **DCSync** — lecture des secrets par réplication (surveillée par les SOC).
- **Tier-0 (T0)** — le niveau d'administration le plus sensible : ce qui contrôle l'AD.

---

## 1. Le problème

Lors d'une migration AD (ADMT/PES, ou toute synchronisation ne transportant que le hash NT), seul le **hash NT** (clé RC4, etype 23) est transféré. Les **clés Kerberos AES** (etypes 17/18) ne sont **pas** copiées. Tant que les contrôleurs de domaine acceptent RC4, ces comptes fonctionnent encore. Dès qu'ils le **refusent** (stratégie « Configurer les types de chiffrement autorisés pour Kerberos » limitée à AES), ces comptes ne s'authentifient plus en Kerberos : en labo, demande refusée avec le code `0xE`, aucun chiffrement commun. Les comptes **créés nativement** dans la cible n'ont pas le problème (AES généré à la création).

## 2. Ce qui est cryptographiquement impossible

On ne « convertit » pas un hash NT en clé AES.

```
clé AES = PBKDF2-HMAC-SHA1( mot_de_passe_en_clair, sel, 4096 itérations )   [RFC 3962]
hash NT = MD4( mot_de_passe )   — sans sel, à sens unique
```

Le clair et le sel, nécessaires au calcul AES, **ne sont pas contenus** dans le hash NT. Aucune fonction `hash NT → clé AES` n'existe. Les clés AES n'apparaissent qu'à un **événement mot de passe en clair** (changement/reset/synchro) **ou** si elles existent déjà ailleurs et qu'on les réimporte.

## 3. L'idée : les clés AES existent déjà dans la base source

À chaque définition/changement de mot de passe à un niveau fonctionnel **≥ 2008**, le DC génère **simultanément** toutes les clés supportées : hash NT (RC4) **et** clés AES128/256, côte à côte dans `supplementalCredentials`. Donc pour tout compte dont le mot de passe a été changé après le passage DFL 2008 (≈ 2010-2013 pour la plupart des parcs), **les clés AES existent déjà dans le NTDS source** — ADMT ne les a simplement pas recopiées. On peut les ré-extraire et les réinjecter.

**Trois populations en découlent, et l'outil les sépare automatiquement :**
- **Population C — récupérable (`C_Reinject`)** : comptes dont les clés AES **existent dans la source**. On les réinjecte → AES restauré **sans reset**. C'est la **grande majorité** des utilisateurs actifs.
- **Population B — irréductible (`B_PasswordEvent`)** : comptes **sans AES même dans la source** (dormants, mot de passe jamais changé depuis > 12-15 ans). Aucune clé à copier → seul un **événement mot de passe** (synchro / changement / reset) les corrige. On la **mesure avant** de se lancer, pour savoir ce qui restera à traiter autrement.
- **Population P — mot de passe changé depuis la migration (`MdpDifferent`)** : la source ne contient que l'**ancien** mot de passe. La réinjecter le **remettrait en service** et bloquerait l'utilisateur. L'outil ne l'écrit **jamais**. Si le changement a eu lieu dans la cible, les clés AES y ont de toute façon été générées.

## 4. Le sel, et le renommage de domaine

Une clé AES est **salée** : `sel = REALM (nom DNS en MAJUSCULES) + nom du principal`. Si la migration **renomme le domaine** (realm), le sel « par défaut » change. La clé source n'est alors valide dans la cible que si **le KDC cible annonce le sel d'origine** (source) qu'on lui copie, pour que le mot de passe inchangé de l'utilisateur dérive bien la clé copiée. C'est le point qu'aucune documentation ne garantit explicitement — et que le laboratoire a tranché (§6).

## 5. Solution : réinjection hors ligne, sel préservé

**Primitive :** `Set-ADDBAccountPasswordHash -NTHash <src> -SupplementalCredentials <src>` (DSInternals) écrit, dans une base `ntds.dit` **hors ligne**, le hash NT **et** la structure `supplementalCredentials` complète (clés AES + sel). Le cmdlet n'ayant pas le clair, il ne recalcule rien : il réécrit les octets de clé et le sel **tels quels** (ré-encapsulés sous la boot key cible). Le **sel d'origine est donc préservé**. La documentation DSInternals précise que ce cmdlet permet aussi la migration de mots de passe entre bases ou entre forêts sans qu'une relation d'approbation soit en place (« Also enables cross-database / cross-forest password migration without the requirement of a domain trust being in place. »).

**Règle du hash identique.** L'injecteur n'écrit un compte que si son hash NT est **le même** dans la source et dans la cible. Même hash = même mot de passe : seules les clés AES s'ajoutent. Hash différent = mot de passe changé, ou **homonyme** (deux personnes avec le même `sAMAccountName`) : le compte est écarté. Les hash sont comparés en mémoire, jamais affichés ni journalisés.

**Effets de bord, inévitables avec ce cmdlet**, sur chaque compte écrit :
- `pwdLastSet` passe à la date de l'injection : l'**âge du mot de passe repart de zéro**, et une éventuelle obligation de changer le mot de passe à la prochaine ouverture de session est levée. La valeur d'avant est gardée dans le journal (`CiblePwdLastSet`, vide = changement exigé).
- l'**historique des mots de passe** est réduit au mot de passe courant.

## 6. Validation en laboratoire

### 6.1 Banc d'essai
- **Source :** domaine `OLD.LOCAL` (realm `OLD.LOCAL`).
- **Cible :** domaine `NEW.LOCAL` (realm `NEW.LOCAL`) — **nom différent = vrai test cross-realm**. Deux DC : `DC1` (PDC/FSMO) et `DC2`.
- **Versions :** Windows Server 2022 (build 20348.5870), DSInternals 7.2. Détail dans [`PROOFS.md`](PROOFS.md).
- Lecture des bases **hors ligne** via copie IFM (`ntdsutil "activate instance ntds" "ifm" "create full <dossier>"`), module DSInternals.

### 6.2 Primitive — 1 compte, cross-realm
1. Source `c0000001` : `AES256 + AES128` présents, sel `OLD.LOCALc0000001`.
2. Cible `c0000001` ramené à l'état « migré ADMT » (hash NT seul, AES effacé via `Set-SamAccountPasswordHash`) → **`RC4_ONLY`**.
3. Injection hors ligne des clés source (NT + `supplementalCredentials`) dans la base cible → **`AES_OK`**, sel conservé `OLD.LOCAL…` (et non `NEW.LOCAL…`).
4. Connexion en **Kerberos pur** (`Test-KerberosBind`), mot de passe **inchangé** → **réussie**, sur les deux DC, puis **depuis un poste membre** vers un DC qui **refuse RC4**, partage SMB compris.

**Preuves :** événement `4768`, code `0x0`, **`PreAuthEncryptionType = 0x12`** (AES256). Sur le DC en AES seul, le **même compte** est refusé avant l'injection (`0xE`) et accepté après ; un compte jamais réinjecté reste refusé. Le champ `TicketEncryptionType` et la clé de session, eux, ne prouvent rien : voir §9.5.

**Conclusion :** le KDC cible (realm renommé) **annonce le sel source copié**. La réinjection cross-realm fonctionne, sans reset, transparente pour l'utilisateur.

### 6.3 Masse & cycle complet
- **Montée progressive** (jusqu'à 10 000 comptes de labo appariés par `sAMAccountName`, versions antérieures à la v4) : **0 erreur**, échantillons `AES_OK` + sel source.
- **Cycle complet réel sur 2 DC** : injection de tout le périmètre sur la **base vivante** de `DC1` (NTDS arrêté), validation locale, puis **ouverture de la réplication** vers `DC2` → **les deux DC servent l'AES** avec la clé réinjectée. C'est précisément ce qu'ADMT ne fait pas.

Classement automatique, visible dès le **dry-run** et dans le journal :

| Scénario | Signification | Écrit ? |
|---|---|---|
| `C_Reinject` | AES dans la source, même hash NT, pas d'AES dans la cible | **oui** |
| `MdpDifferent` | hash NT différent : mot de passe changé, ou homonyme | non |
| `DejaAES` | même hash NT, la cible a déjà ses clés AES | non |
| `B_PasswordEvent` | pas d'AES dans la source | non |
| `SelfHealing` | compte machine, gMSA, approbation | non |
| `Exclu` | compte intégré (RID < 1000, côté source **ou** cible), `-ExcludeSam` | non |
| `AbsentCible` | pas de compte de ce nom dans la cible | non |

## 7. Outillage (module PowerShell)

| Script | Rôle |
|---|---|
| `Measure-KerberosKeyState.ps1` | Audit **générique** : état réel des clés (AES/RC4/sel) par compte, **streamé** vers CSV + synthèse (tenable à grande échelle). `Compare-KerberosKeyState` : diff source/cible (`LOST_AES`, `SOURCE_NO_AES`, `SaltChanged`). |
| `Test-KerberosAesCrossRealm.ps1` | `Show-KeyState` (mesure 1 compte), `Invoke-OfflineKeyCopy` (injection 1 compte sur base vivante : arrêt/redémarrage NTDS **+ dépendants dont le KDC**), `Test-KerberosBind` (connexion Kerberos pure), `Get-KerberosLogonVerdict` (**lit** les 4768/4771 : `AES_PROUVE`, `PAS_AES`, `NON_CONCLUANT`, `ECHEC` ou `AUCUN`). |
| `Invoke-AesKeyReinjection.ps1` | **Injecteur de masse, deux passes** : (1) index de la cible, lecture source, classement (§6.3) et collecte des comptes C ; (2) **écriture pipeline** (base cible ouverte **une seule fois**). **Dry-run par défaut**, `-Limit n`, **`-BatchSize n`** (RAM plafonnée, cf. §8), **exclusion `RID < 1000`**, **hash NT identique exigé** (§5), garde-fou anti-base-vivante (lecture registre), journal CSV **sans secret** et exact compte par compte, même si l'écriture s'interrompt. |
| `New-LabUsers.ps1` | Peuplement de laboratoire : N comptes avec mot de passe (→ clés AES générées). `-StartAt` pour paralléliser. |

## 8. Performance et passage à l'échelle

> Ces mesures datent d'**avant la v4**. La v4 garde la même écriture en pipeline, mais indexe aussi les hash de la cible : temps et mémoire n'ont **pas été remesurés** à cette échelle. À prendre comme ordre de grandeur, et à mesurer chez vous avec `-Limit`.

- **Piège O(N²) (naïf, 1 appel par compte).** Chaque écriture rouvre et re-parcourt toute la base cible → N×M opérations. Mesuré : **10 000 comptes ≈ 3 h** (et des semaines à 500 000).
- **Correction O(N) (pipeline).** Les paramètres `-SamAccountName`, `-NTHash`, `-SupplementalCredentials` acceptent l'entrée **pipeline (ByPropertyName)** : tout le lot dans **un seul** appel, base cible ouverte **une fois**. Écriture **linéaire** confirmée.
- **Mesures (labo, process dédié) :** **100 000 comptes ≈ 36 min, pic RAM ~1,5 Go**. Linéaire ⇒ **500 000 ≈ ~3 h** de calcul hors ligne.
- **RAM = le vrai facteur limitant.** La passe 1 garde en mémoire les `supplementalCredentials` des comptes C : **~13 Ko/compte** ⇒ **~7 Go de pic à 500k sans batch** (rédhibitoire sur un DC 8 Go). *Leçon de méthode : extrapoler sur des points de **même forme** — une extrapolation à 2 points éloignés sous-estimait la pente d'un facteur ~1,6.*
- **Correctif `-BatchSize` : flush par lots pendant la passe 1 → RAM plafonnée.** Mesuré à 100k, `-BatchSize 50000` : pic **~0,9 Go** (vs ~1,5) pour un **temps identique**. À 500k ⇒ **~1 Go**, sûr sur tout DC ; surcoût temps négligeable (quelques ouvertures cible de plus, amorties devant lecture+écriture). **Recommandation : toujours `-BatchSize` (≈50k) à l'échelle.** C'est ce qui rend l'outil **portable** sur des serveurs à mémoire modeste.

> **Note d'honnêteté :** ces ~3 h sont le coût incompressible d'écrire des centaines de milliers de blobs de secrets via DSInternals, pour une opération **unique** (une migration, pas un traitement récurrent). C'est à comparer non pas à « instantané », mais aux alternatives : ADMT ne résout pas l'AES, et un reset de masse touche **tous** les utilisateurs. Les effets de bord du §5 (âge et historique des mots de passe) sont à mettre dans la balance.

## 9. Rendre les clés effectives en production (le point dur)

L'outil écrit dans une **copie hors ligne** (ou la base vivante d'un DC, NTDS arrêté). On ne **remplace pas** un fichier à la place de la prod : on édite **un** DC et on laisse la **réplication AD** propager.

### 9.1 Procédure
1. **Sauvegardes testées.** DC protégé par sauvegarde **application-aware** (Veeam…) ou, à défaut, **Windows Server Backup (System State)** vers un **partage T0** (`\\T0-BACKUP\SystemState`, cf. Annexe A) : restauration supportée, qui **évite le USN rollback** (nouvel invocationID au boot). Vérifier **VM-GenerationID** sur un DC qu'on reverterait par snapshot.
2. Éditer le DC **qu'on peut reverter**, de préférence **non-PDC**. Les autres DC sont protégés par le blocage de la réplication, et par leur propre sauvegarde.
3. **Geler les changements de mot de passe** (prévenir le support, suspendre les synchronisations), noter l'heure `$t0 = Get-Date`, puis synchroniser le DC : `repadmin /syncall <DC> /Ade`. Ensuite `repadmin /options <DC> +DISABLE_OUTBOUND_REPL` → le DC **ne pousse plus** ses changements. ⚠️ Flag posé, ce DC **ne se lit plus** via `Get-ADReplAccount` → vérifier en **offline (IFM)** ou **LDAP**.
4. `Stop-Service NTDS -Force`, puis **snapshot SANS mémoire** (retour à froid → VM-GenerationID fiable).
5. NTDS toujours arrêté : dry-run, lecture du bilan → `Invoke-AesKeyReinjection -Execute` (`-BatchSize 50000` à l'échelle) → `Start-Service NTDS` **+ redémarrer les dépendants** (KDC, DNS, DFSR…).
6. **Valider l'AES en local** (`Test-KerberosBind` puis `Get-KerberosLogonVerdict` = `AES_PROUVE`, `Show-KeyState` offline).
   - ❌ cassé → **revert snapshot** : les autres DC n'ont rien reçu.
   - ✅ ok → contrôler les autres DC **avant** d'ouvrir (encadré ci-dessous), puis étape 7.
7. `repadmin /options <DC> -DISABLE_OUTBOUND_REPL` → `repadmin /syncall <DC> /APed` → `repadmin /replsummary` (viser **0 échec**).
8. Vérifier sur un **autre DC** que l'AES est servi.
9. **Après tout revert :** contrôler **SYSVOL/DFSR** (§9.3 pt 1).

> ⚠️ **Mot de passe changé sur un autre DC pendant l'opération.** Il peut être **écrasé** à l'ouverture de la réplication : à numéro de version égal, l'écriture la plus récente l'emporte, donc l'injection, et l'ancien mot de passe revient (reproduit en labo). La comparaison des hash ne peut pas le voir, car le DC édité n'a pas reçu ce changement. D'où le gel à l'étape 3, et ce contrôle sur **chaque autre DC** avant l'étape 7 :
>
> ```powershell
> Get-ADUser -Filter { PasswordLastSet -gt $t0 } -Properties PasswordLastSet -Server <autre-DC>
> ```
>
> Si un compte **aussi écrit par l'injection** apparaît : revenir au snapshot et recommencer avec `-ExcludeSam <compte>`, ou prévoir une réinitialisation de son mot de passe après l'ouverture.

### 9.2 Les trois couches de rollback
- **Snapshot** (revert **avant** propagation) — d'où l'étape 4. *(Annule l'édition.)*
- **Restauration** (Veeam / System State) — filet **catastrophe** si la base ne démarre plus. Pas un « annuler ».
- **Récupération en avant** — on ne modifie que des **attributs secrets** (aucun objet détruit) : ré-injecter les bonnes clés ou reset les comptes touchés.

### 9.3 Points de vigilance (découverts en labo)
1. **DFSR/SYSVOL après un revert.** Erreurs transitoires (`1202`, `4614`) puis **récupération** (`4604`). `dcdiag /test:DFSREvent` reste « échoué » ~24 h (fenêtre glissante) même si tout est sain → **vérifier plutôt** : `SYSVOL` + `NETLOGON` partagés (`net share`) **et** dernier événement DFSR = `4604`.
2. **Lecture des clés après reprise d'un DC.** `Get-ADReplAccount` est **instable quelques minutes** après un reboot (lectures partielles). Et un DC en `DISABLE_OUTBOUND_REPL` **refuse** cette lecture. → confirmer l'intégrité via **LDAP** (`Get-ADUser -Filter * | Measure-Object`) et les sels via **IFM offline**.
3. **Comptes intégrés (RID < 1000).** À **exclure impérativement** (fait par l'outil) : sel atypique (basé sur le nom d'hôte), et on ne remplace **jamais** l'`Administrateur`/brise-glace/`krbtgt` de la cible par celui de la source — injecter un `krbtgt` étranger casserait **tout** Kerberos du domaine.
4. **Réplication entrante en `8524` (DNS) après reboot d'un DC.** Un CNAME `…_msdcs` périmé fait échouer la jambe **entrante** (sans lien avec l'injection). **Remède :** sur le DC concerné, `ipconfig /registerdns ; nltest /dsregdns ; Restart-Service Netlogon`, puis **forcer toutes les NC** (console *Sites et services* → « Répliquer maintenant », ou `repadmin /syncall`). `replsummary` fait foi de l'état courant (viser 0/5 dans les deux sens).

### 9.4 Piège de validation — repli NTLM silencieux
Tester le logon avec un bind `DirectoryEntry` (ou tout *Negotiate*) est **trompeur** : si Kerberos achoppe, SSPI **retombe sur NTLM** avec le hash NT — que le compte conserve — **sans toucher l'AES**, et `0x18` ne bloque **pas** NTLM. Symptôme : bind « réussi » mais **aucun 4768** (un 4776 à la place). **Remède :** `Test-KerberosBind`, qui force `LdapConnection` avec **`AuthType.Kerberos`** (aucun repli NTLM).

### 9.5 Piège de validation — le `0x12` qui ne prouve rien
Un compte qui n'a **que** RC4 produit lui aussi un `4768` avec `TicketEncryptionType = 0x12` et une clé de session AES : le ticket est chiffré avec la clé de **`krbtgt`**, pas avec celle du compte. `klist` a le même défaut. Et `msDS-SupportedEncryptionTypes = 0x18` posé sur un **utilisateur** n'empêche pas sa pré-authentification RC4 ; c'est la stratégie du **DC** qui la bloque.

**La preuve** est le champ **`PreAuthEncryptionType`** : `0x12` / `0x11` = la clé AES du compte a servi, `0x17` = RC4. Il est présent sur le build testé ; s'il manque (Windows non à jour), `Get-KerberosLogonVerdict` répond `NON_CONCLUANT` au lieu de conclure. Vérifier aussi `Status = 0x0` : un `4768` est également journalisé en cas d'échec. Pour voir les refus, l'audit Kerberos doit être actif en succès **et en échec** (commande dans [`../lab/README.md`](../lab/README.md)).

## 10. Population irréductible & auto-réparants

- **Population B (irréductible, cf. §3) :** aucune clé AES à copier → seul un **événement mot de passe** (synchro / changement / reset) la corrige. L'audit **chiffre** cette population (`SOURCE_NO_AES`) avant de se lancer.
- **Auto-réparants :** comptes **machines** (~30 j), **gMSA/dMSA** — aucune action, hors pont RC4 le temps d'un cycle.

## 11. Procédure de bascule globale (vue d'ensemble)

1. **Mesurer** → dry-run : populations **C**, **B** et **P**.
2. **Pont RC4+AES** (`msDS-SupportedEncryptionTypes = 0x3C`) sur la population affectée.
3. **Réinjecter** la population C (hors ligne/DC arrêté, `-BatchSize` à l'échelle, puis réintroduction §9).
4. **Burn-down** de la population B au fil des changements de mot de passe.
5. **Porte GO/NO-GO** : plus aucun compte actif sans AES **et** plus aucun ticket RC4 (4769 etype `0x17`) ni pré-authentification RC4 (4768, `PreAuthEncryptionType = 0x17`) → bascule `0x18` + désactivation RC4 **sur les DC**.

## 12. Sécurité opérationnelle (non négociable)

- `ntds.dit`, ruches `SYSTEM`, IFM, sauvegardes System State, exports = **secrets de plus haut niveau** : support **Tier-0**, chiffré, isolé, tracé, **détruit** après usage. Une copie IFM = l'ensemble des secrets du domaine.
- Les lectures par réplication (`Get-ADReplAccount`) déclenchent les **mêmes alertes que DCSync** : prévenir le SOC, fenêtre planifiée, compte dédié traçable. En labo, préférer la lecture **offline** IFM (admin local du DC suffisant).
- **Jamais** d'écriture sur une base **montée** : hors ligne / NTDS arrêté uniquement (garde-fou dans l'injecteur).
- **Jamais** de mot de passe en clair en journal ; les journaux de l'outil ne contiennent **aucun secret**.

## 13. Limites & recommandation

- Méthode **non supportée Microsoft** (édition directe de `ntds.dit`). À **répéter en laboratoire**, adosser à une **restauration testée** et à un **avis sécurité** avant toute prod.
- Recommandation : traiter la population **C** par réinjection (transparent) **et** laisser la population **B** se résorber par la synchro existante sous pont RC4, plutôt qu'un reset généralisé. Décider go/no-go **sur mesures**.

## 14. Prérequis

- Windows Server, niveau fonctionnel **≥ 2008** (pour que les clés AES existent dans la source).
- **DSInternals** (module PowerShell, par M. Grafnetter), PowerShell 5.1.
- Accès **hors ligne** à une copie de la base source (IFM, sauvegarde System State restaurée, ou snapshot) et à la base cible à éditer.
- Un environnement de **laboratoire isolé** pour répéter avant toute prod.

## 15. Références

- [RFC 3962](https://www.rfc-editor.org/rfc/rfc3962) — AES Encryption for Kerberos 5 (dérivation PBKDF2 + DK, 4096 itérations).
- Microsoft — AD Hardening Series : *Enforcing AES for Kerberos* (ADMT ne synchronise que le hash NTLM ; reset = génération des clés).
- [DSInternals](https://github.com/MichaelGrafnetter/DSInternals) (Grafnetter) — `Get-ADDBAccount` / `Get-ADReplAccount` / `Set-ADDBAccountPasswordHash` (entrée pipeline ByPropertyName) / `Set-SamAccountPasswordHash` / `Get-BootKey`.
- Microsoft — bascule RC4→AES du KDC (durcissement Kerberos récent).

## Annexe A — Sauvegarde d'état système (Windows Server Backup)

Filet « catastrophe » **supporté** pour un DC : une restauration *System State* réinitialise l'invocationID au boot → **pas de USN rollback**. Utile notamment pour un DC qu'on ne peut pas snapshotter.

```powershell
# Installer la fonctionnalité (une seule fois)
Install-WindowsFeature Windows-Server-Backup

# Sauvegarde d'état système vers un partage Tier-0
wbadmin start systemstatebackup -backupTarget:\\T0-BACKUP\SystemState -quiet

# Vérifier la sauvegarde
wbadmin get versions -backupTarget:\\T0-BACKUP\SystemState
```

Restauration (si nécessaire) : démarrer le DC en **mode restauration des services d'annuaire (DSRM)**, puis `wbadmin start systemstaterecovery …`. Le partage cible **contient les secrets du domaine** → **secret Tier-0** : isolé, chiffré, accès tracé, détruit après usage.

---

*Auteur : **Ahsen Assika**. Licence : **MIT** (fichier `LICENSE` à la racine du dépôt). Outil fourni « en l'état », sans garantie ; usage à vos propres risques, en laboratoire d'abord.*
