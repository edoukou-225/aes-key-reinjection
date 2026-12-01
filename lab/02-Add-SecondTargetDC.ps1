<#
  Lab de rejeu — Étape 2 (OPTIONNELLE).
  Ajoute un 2e DC (DC2) à la forêt NEW.LOCAL, pour rejouer le CYCLE COMPLET
  (réplication inter-sites + ouverture de réplication après injection).

  Prérequis : VM déjà JOINTE au domaine NEW.LOCAL, DNS pointant sur DC1.
  À exécuter en admin du domaine NEW.LOCAL. Le serveur REDÉMARRE.
#>
#Requires -RunAsAdministrator
#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

Install-WindowsFeature AD-Domain-Services -IncludeManagementTools | Out-Null
Import-Module ADDSDeployment

# (Optionnel) Créer un 2e site pour mimer deux campus. À lancer UNE fois, sur DC1 :
#   New-ADReplicationSite 'SiteB'
#   New-ADReplicationSubnet -Name '10.0.2.0/24' -Site 'SiteB'
#   New-ADReplicationSiteLink -Name 'A-B' -SitesIncluded 'Default-First-Site-Name','SiteB'

# Site du nouveau DC : remplace par 'SiteB' si tu as créé le 2e site ci-dessus.
# (Pas de commentaire en fin de ligne apres un backtick : ca casse la continuation.)
$SiteName = 'Default-First-Site-Name'

$dsrm = Read-Host -AsSecureString 'Mot de passe DSRM'
# Nom du compte admin selon la langue d'installation : NEW\Administrateur (FR) ou NEW\Administrator (EN).
$cred = Get-Credential -Message 'Admin du domaine NEW.LOCAL (ex. NEW\Administrateur ou NEW\Administrator)'

Install-ADDSDomainController `
    -DomainName 'NEW.LOCAL' -InstallDns `
    -SiteName $SiteName `
    -Credential $cred `
    -SafeModeAdministratorPassword $dsrm `
    -Force
# Le serveur redémarre automatiquement en fin de promotion.
