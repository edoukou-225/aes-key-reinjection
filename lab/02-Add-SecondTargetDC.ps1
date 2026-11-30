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

$dsrm = Read-Host -AsSecureString 'Mot de passe DSRM'
$cred = Get-Credential 'NEW\Administrateur'

Install-ADDSDomainController `
    -DomainName 'NEW.LOCAL' -InstallDns `
    -SiteName 'Default-First-Site-Name' `   # remplace par 'SiteB' si tu as créé le 2e site
    -Credential $cred `
    -SafeModeAdministratorPassword $dsrm `
    -Force
# Le serveur redémarre automatiquement en fin de promotion.
