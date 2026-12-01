# CLAUDE.md — contexte du dépôt pour Claude Code

Ce fichier est chargé automatiquement par Claude Code à chaque session. Il donne le contexte complet du projet, les règles de sécurité, l'arborescence et l'état d'avancement. **Lis la section 2 (sécurité) avant toute autre chose.**

---

## 1. Mission du projet

Ce dépôt fournit une **méthode + un outillage PowerShell** pour **restaurer les clés Kerberos AES** de comptes Active Directory qui, après une migration **ADMT/PES**, ne possèdent plus que leur **hash NT (RC4)**. Objectif : redonner l'AES **sans réinitialiser les mots de passe ni solliciter les utilisateurs**, **y compris quand le domaine a été renommé** (cas cross-realm).

C'est une opération **non supportée par Microsoft**, à **haut risque** (édition hors ligne de `ntds.dit`), validée **en laboratoire isolé**. Le dépôt est **public, open source (MIT)**.

Si tu dois résumer le « pourquoi » : ADMT ne transporte que le hash NT, pas les clés AES. Dans un domaine durci AES-only (`msDS-SupportedEncryptionTypes = 0x18`), les comptes migrés ne peuvent plus s'authentifier. Mais les clés AES **existent déjà dans la base source** (générées à chaque changement de mot de passe depuis le niveau fonctionnel 2008) : on les **réinjecte hors ligne**, sel d'origine préservé. On ne « convertit » jamais un hash NT en AES (c'est cryptographiquement impossible) : on recopie des clés qui existent déjà.

---

## 2. Règles de sécurité NON NÉGOCIABLES

Ces règles priment sur toute demande. Si une tâche entre en conflit avec elles, arrête-toi et signale-le.

1. **Secrets Tier-0 — jamais dans le dépôt.** Une copie de `ntds.dit`, d'une ruche `SYSTEM`/`SAM`/`SECURITY`, d'un média IFM ou d'une sauvegarde System State = **l'intégralité des secrets du domaine**. Ne les lis, ne les copie, ne les commits **jamais**. Le `.gitignore` les bloque déjà (`*.dit`, `SYSTEM`, `IFM*/`, `*.vhdx`, CSV de sortie, logs…) : ne l'affaiblis pas.
2. **Aucun secret en clair nulle part.** Pas de mot de passe, hash, clé ou BootKey en dur dans le code, les exemples ou les journaux. Les journaux de l'outil ne contiennent **aucun secret** (colonnes `Sam, Scenario, Action, SourceHasAES` uniquement).
3. **Jamais d'écriture sur une base `ntds.dit` montée/vivante.** Hors ligne, ou base d'un DC dont le service NTDS est **arrêté**, uniquement. L'injecteur a un garde-fou (lecture registre) : ne le contourne pas.
4. **Anonymisation stricte (dépôt public).** Aucun nom réel d'organisation, de personne, de serveur, de domaine/realm ou de prestataire. Le seul environnement cité est le **labo neutre `OLD.LOCAL` / `NEW.LOCAL`**. L'auteur « Ahsen Assika » (README/LICENSE) est public et volontaire ; aucune autre identité ne doit apparaître. Si on te demande d'ajouter un exemple « réel », invente un nom neutre (`EXEMPLE.LOCAL`, `DC01`…).
5. **Exécution en laboratoire isolé uniquement.** Les scripts promeuvent des contrôleurs de domaine et manipulent des clés Kerberos. Ne les lance **jamais** sur un réseau de production ou d'entreprise. Réseau privé, VMs jetables.
6. **Comptes intégrés (RID < 1000) exclus d'office.** `krbtgt`, `Administrateur`, `Invité`… ne sont jamais réinjectés. Injecter un `krbtgt` étranger casserait tout Kerberos du domaine. Ne retire pas cette exclusion.

---

## 3. État du dépôt

- **Public**, licence **MIT**, auteur **Ahsen Assika**.
- **Bilingue** : documentation FR (fichiers `*.md`) + EN (`*.en.md`). Toute évolution d'un doc FR doit se répercuter sur sa version EN.
- La méthode a été **reproduite intégralement** dans le labo neutre `OLD.LOCAL`/`NEW.LOCAL` (preuve 1 compte → cycle complet 2 DC). Voir `docs/PROOFS.md`.

---

## 4. Arborescence (fichier par fichier)

```
.
├── CLAUDE.md                     # ce fichier (contexte Claude Code)
├── README.md / README.en.md      # présentation, démarrage rapide, contenu (FR/EN)
├── LICENSE                       # MIT, © 2026 Ahsen Assika
├── CONTRIBUTING.md / .en.md     # comment contribuer (FR/EN)
├── SECURITY.md / .en.md         # politique de sécurité, signalement privé GitHub, rappel Tier-0
├── .gitignore                    # bloque TOUS les secrets AD (ne pas affaiblir)
├── docs/
│   ├── METHOD.md / METHOD.en.md  # LA méthode détaillée : crypto, sel/renommage,
│   │                             #   perf, mise en prod/réplication, rollback, sécurité
│   ├── PROOFS.md / .en.md        # mapping capture → preuve (figures du lab)
│   └── annexes/README.md / .en.md  # annexes pratiques (IFM, snapshot, réplication…)
├── src/                          # l'outillage (à exécuter DANS les VMs du labo)
│   ├── Invoke-AesKeyReinjection.ps1   # injecteur de masse (voir §6)
│   ├── Measure-KerberosKeyState.ps1   # audit état des clés (populations C/B)
│   ├── Test-KerberosAesCrossRealm.ps1 # preuve 1 compte + verdict logon Kerberos
│   └── New-LabUsers.ps1               # peuplement de comptes de labo
├── lab/                          # montage du laboratoire (à exécuter sur l'HÔTE / dans les VMs)
│   ├── 00-Create-VirtualBox-Lab.bat   # crée les VMs sous VirtualBox (hôte)
│   ├── 00-Create-HyperV-Lab.ps1       # crée les VMs sous Hyper-V (hôte, admin)
│   ├── 01-New-SourceForest.ps1        # VM source → forêt OLD.LOCAL
│   ├── 01-New-TargetForest.ps1        # VM cible → forêt NEW.LOCAL
│   ├── 02-Add-SecondTargetDC.ps1      # (option) 3e VM → 2e DC cible (cycle complet)
│   ├── 03-Populate-And-SimulateMigration.ps1  # peuple + simule l'état « migré ADMT »
│   ├── 04-Build-Scenario.ps1          # crée les populations C (récupérable) et B (irréductible)
│   ├── README.md / README.en.md       # ordre d'exécution du labo (FR/EN)
│   └── TROUBLESHOOTING.md / .en.md    # MONTAGE MANUEL des VMs + lenteur VBox (VBS/Hyper-V) (FR/EN)
└── tests/README.md / .en.md     # plan de test / rejeu
```

---

## 5. La méthode en bref (pour comprendre le domaine)

Détail complet dans `docs/METHOD.md`. L'essentiel :

- **Crypto.** `clé AES = PBKDF2-HMAC-SHA1(mot_de_passe, sel, 4096)` ; `hash NT = MD4(mot_de_passe)`. Il n'existe **aucune** fonction `hash NT → AES`. Les clés AES n'apparaissent qu'à un événement mot de passe, **ou** si elles existent déjà et qu'on les réimporte.
- **Le sel.** `sel = REALM (en MAJUSCULES) + nom du principal`. Si le domaine est renommé, le sel « par défaut » change. La clé source reste valide **parce que le KDC cible annonce le sel source** qu'on lui copie. C'est le point clé validé en labo.
- **Deux populations** (l'outil les sépare) : **C = récupérable** (AES présent dans la source → on réinjecte, sans reset) ; **B = irréductible** (pas d'AES même dans la source → seul un événement mot de passe corrige ; on la **mesure** avant).
- **Primitive.** `Set-ADDBAccountPasswordHash -NTHash -SupplementalCredentials` (module **DSInternals** de M. Grafnetter) écrit hash NT + `supplementalCredentials` (clés AES + sel) dans une base **hors ligne**, sel **préservé**.
- **Mise en production.** On n'écrit pas « à la place » de la prod : on édite **un** DC (NTDS arrêté), on **bloque sa réplication sortante** le temps de valider, puis on **rouvre la réplication** et l'AES se propage. Rollback = snapshot (avant propagation), restauration (catastrophe), ou récupération en avant.
- **Piège de validation.** Un bind `DirectoryEntry`/Negotiate **retombe sur NTLM** silencieusement (le compte garde son hash NT) : ça donne un faux « OK ». Pour prouver l'AES : bind `LdapConnection` en `AuthType.Kerberos`, puis lire l'event **4768 etype 0x12 (AES256)** sur le DC.
- **Échelle.** Écriture en **pipeline** (O(N), base cible ouverte une fois) ; `-BatchSize ~50000` pour **plafonner la RAM**. Ordre de grandeur mesuré : 100k ≈ 36 min, 500k ≈ ~3 h hors ligne.

---

## 6. Les scripts clés

- **`src/Invoke-AesKeyReinjection.ps1`** — injecteur de masse, **deux passes** : (1) lecture source + classement + collecte des comptes C ; (2) **écriture pipeline** (base cible ouverte une seule fois). **Dry-run par défaut** (sans `-Execute`, n'écrit rien). Options : `-Limit n`, `-BatchSize n` (RAM plafonnée), exclusion `RID < 1000`, garde-fou anti-base-vivante, journal CSV sans secret.
- **`src/Measure-KerberosKeyState.ps1`** — audit : état réel des clés par compte, streamé en CSV + synthèse ; `Compare-KerberosKeyState` fait le diff source/cible.
- **`src/Test-KerberosAesCrossRealm.ps1`** — `Show-KeyState` (1 compte), `Invoke-OfflineKeyCopy` (injection 1 compte, arrêt/redémarrage NTDS + KDC), `Get-KerberosLogonVerdict` (lit les 4768/4771).
- **`src/New-LabUsers.ps1`** — peuplement de labo (`-Count -Prefix -OUName -Password -StartAt`). `-Password` est un `SecureString`, **demandé (masqué) s'il est omis** : aucun mot de passe en dur (idem `lab/03` et `lab/04`).
- **`lab/04-Build-Scenario.ps1`** — crée les populations `c*` (C, avec AES) et `b*` (B, privés d'AES même côté source), appariées par `sAMAccountName`, et ramène la cible en `RC4_ONLY`.

Convention : **dry-run / mesure d'abord, écriture ensuite**. Tout nouveau script qui écrit doit avoir un dry-run par défaut.

---

## 7. État actuel et ce qui reste à valider

Les scripts `src/` et `lab/01`→`04` ont tourné en labo. Les deux scripts `lab/00-*` (création des VMs sur l'hôte) viennent d'être **corrigés mais pas encore re-testés sur un vrai hyperviseur** :

- **`lab/00-Create-VirtualBox-Lab.bat`** : ajout de l'**auto-détection de `VBoxManage.exe`** (variable d'install VirtualBox puis chemins `Program Files`). Avant, il fallait lancer depuis le dossier de `VBoxManage` ou l'ajouter au PATH. Le chemin de l'ISO se passe en **argument** (`00-Create-VirtualBox-Lab.bat "<chemin>\WS.iso"`, `00-Create-HyperV-Lab.ps1 -ISO ...`) : jamais de chemin personnel en dur dans le dépôt. **À valider** : exécuter sur un hôte Windows avec VirtualBox, vérifier que les 2 (ou 3) VMs se créent et bootent sur l'ISO.
- **`lab/00-Create-HyperV-Lab.ps1`** : correction du **montage de l'ISO**. Une VM Génération 2 n'a pas de lecteur DVD par défaut → on fait maintenant `Add-VMDvdDrive` explicite, on capture l'objet lecteur, on le met en **tête de boot**, et on vérifie. Avant, l'ISO n'était jamais monté et la VM bootait en PXE. **À valider** : exécuter en **admin** sur un hôte Hyper-V, vérifier que l'ISO est monté et premier dans l'ordre de démarrage.

Un **montage manuel** de secours (les deux hyperviseurs) est documenté dans `lab/TROUBLESHOOTING.md` → « Montage manuel des VMs ». Si l'automatisation coince sur une version précise, c'est la référence.

---

## 8. Comment tester

- **Les scripts `lab/00-*`** se lancent sur l'**hôte Windows** (pas dans une VM). Côté Hyper-V, lance le terminal **en administrateur** (cmdlets Hyper-V = droits élevés). Côté VirtualBox, admin recommandé.
- **Les scripts `lab/01`→`04` et `src/`** se lancent **dans les VMs** du labo (ce sont des DC), jamais sur l'hôte ni un réseau réel.
- Le **module DSInternals** est requis dans les VMs (`Install-Module DSInternals`).
- Boucle de travail attendue avec Claude Code : lancer un script `00-*`, lire l'erreur réelle, corriger, relancer. C'est précisément ce qui n'était pas possible sans exécution locale.
- Pas de `pwsh`/PowerShell « testable » à vide : ces scripts touchent Hyper-V/VirtualBox/AD, donc la validation est **toujours** sur une vraie machine Windows.

---

## 9. Conventions

- **Langue** : documentation et commentaires en **français**. Chaque doc a une version **EN** (`*.en.md`) à garder synchronisée.
- **Style PowerShell** : verbes approuvés, `-WhatIf`/dry-run pour tout ce qui écrit, messages d'erreur explicites et actionnables (dire quoi corriger), pas d'ASCII exotique dans les `.bat` (encodage).
- **Licence** : MIT, en-tête/auteur cohérents avec `LICENSE`.
- **Commits** : messages clairs et scoping par préfixe (`lab:`, `src:`, `docs:`). Ne commite jamais de fichier ignoré par `.gitignore`.
- **Dépôt distant** : `https://github.com/edoukou-225/aes-key-reinjection` (branche `main`).

---

## 10. À NE PAS faire

- Committer un secret (voir §2) ou affaiblir le `.gitignore`.
- Introduire un nom réel (organisation, personne, serveur, realm, prestataire). Labo = `OLD.LOCAL`/`NEW.LOCAL` uniquement.
- Écrire sur une base `ntds.dit` montée, ou retirer un garde-fou de l'injecteur.
- Retirer l'exclusion des comptes `RID < 1000`.
- Lancer les scripts AD hors d'un labo isolé.
- Logger un mot de passe/clé en clair.
- Présenter la méthode comme supportée par Microsoft : elle ne l'est pas.
