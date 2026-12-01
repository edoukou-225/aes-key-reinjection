# Sécurité

*🇬🇧 English version: [`SECURITY.en.md`](SECURITY.en.md)*

## Nature de l'outil
Cet outil réalise une **remédiation défensive de migration** : il réinjecte des clés Kerberos AES **déjà présentes** dans une base source afin de restaurer l'authentification de comptes migrés. Il n'introduit aucune capacité au-delà de ce que le module public [DSInternals](https://github.com/MichaelGrafnetter/DSInternals) documente déjà.

## Manipulation de secrets (Tier-0)
Toute copie de `ntds.dit`, de ruche `SYSTEM`, d'IFM ou de sauvegarde System State **contient l'intégralité des secrets du domaine**. Traitez ces artefacts comme du **Tier-0** : stockage **chiffré**, **isolé**, accès **tracé**, et **destruction après usage**. Les lectures par réplication (`Get-ADReplAccount`) déclenchent les **mêmes alertes que DCSync** : prévenez votre SOC et planifiez une fenêtre.

## Usage responsable
- **Jamais** sur une base **montée** (DC en service) : hors ligne / NTDS arrêté uniquement.
- **Jamais** en production sans **sauvegardes testées** et **avis sécurité** (audit PASSI ou équivalent).
- **Répétez en laboratoire isolé** avant toute prod.

## Signaler un problème
- **Vulnérabilité ou problème de sécurité** : utilisez le **signalement privé de GitHub** (onglet *Security* du dépôt → *Report a vulnerability*). Le rapport n'est visible que du mainteneur ; merci de ne pas ouvrir d'*issue* publique pour ce type de problème.
- **Bug ou question** : ouvrez une *issue*.
- Dans tous les cas, **aucune donnée sensible** : pas d'extrait de `ntds.dit`, de hash, de clé, de nom réel de domaine ou de compte.
