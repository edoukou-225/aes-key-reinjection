<#
  Lab de rejeu — Étape 1 (SOURCE).
  À exécuter sur la VM destinée à être le DC SOURCE, en administrateur local,
  dans un réseau ISOLÉ. Promeut une nouvelle forêt OLD.LOCAL. Le serveur REDÉMARRE.

  ⚠️ Laboratoire isolé uniquement. Jamais en production ni sur un réseau d'entreprise.
#>
#Requires -RunAsAdministrator
#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

Install-WindowsFeature AD-Domain-Services -IncludeManagementTools | Out-Null
Import-Module ADDSDeployment

$dsrm = Read-Host -AsSecureString 'Mot de passe DSRM (restauration des services d''annuaire)'

# ForestMode/DomainMode = WinThreshold (2016) => DFL/FFL >= 2008, condition pour que les
# clés AES soient générées à chaque mot de passe. Adapte si ta VM est en 2012 R2.
Install-ADDSForest `
    -DomainName 'OLD.LOCAL' -DomainNetbiosName 'OLD' `
    -ForestMode 'WinThreshold' -DomainMode 'WinThreshold' `
    -InstallDns -SafeModeAdministratorPassword $dsrm `
    -Force
# Le serveur redémarre automatiquement en fin de promotion.
