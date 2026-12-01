<#
  Lab de rejeu — Étape 1 (CIBLE).
  À exécuter sur la VM destinée à être le DC CIBLE (DC1), en administrateur local,
  dans un réseau ISOLÉ. Promeut une nouvelle forêt NEW.LOCAL (nom DIFFÉRENT de la
  source = vrai test cross-realm). Le serveur REDÉMARRE.

  ⚠️ Laboratoire isolé uniquement. Jamais en production ni sur un réseau d'entreprise.
#>
#Requires -RunAsAdministrator
#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

Install-WindowsFeature AD-Domain-Services -IncludeManagementTools | Out-Null
Import-Module ADDSDeployment

$dsrm = Read-Host -AsSecureString 'Mot de passe DSRM (restauration des services d''annuaire)'

Install-ADDSForest `
    -DomainName 'NEW.LOCAL' -DomainNetbiosName 'NEW' `
    -ForestMode 'WinThreshold' -DomainMode 'WinThreshold' `
    -InstallDns -SafeModeAdministratorPassword $dsrm `
    -Force
# Le serveur redémarre automatiquement en fin de promotion.
