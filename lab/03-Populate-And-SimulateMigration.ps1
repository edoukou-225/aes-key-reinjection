<#
  Lab de rejeu — Étape 3 : peupler les deux domaines et créer l'état « migré ADMT »
  (RC4 seul) côté cible, pour pouvoir prouver RC4_ONLY -> AES_OK.

  À exécuter DEUX fois : une sur le DC SOURCE (-Role Source), une sur le DC CIBLE
  (-Role Target). Même préfixe/nombre des deux côtés => comptes appariés par sAMAccountName.

  Dépendances : src\New-LabUsers.ps1, src\Test-KerberosAesCrossRealm.ps1, module DSInternals.
#>
#Requires -RunAsAdministrator
#Requires -Version 5.1
param(
    [Parameter(Mandatory)][ValidateSet('Source','Target')][string] $Role,
    [int]    $Count    = 2000,
    # Mot de passe des comptes de labo : jamais en dur, demandé (masqué) s'il est omis.
    # Il doit être IDENTIQUE côté Source et côté Target (sinon la preuve de logon échoue).
    [SecureString] $Password,
    [string] $Prefix   = 'u'
)
$ErrorActionPreference = 'Stop'
Import-Module DSInternals -ErrorAction Stop
if (-not $Password -or $Password.Length -eq 0) {
    $Password = Read-Host -AsSecureString 'Mot de passe des comptes de labo (le MEME dans la source et la cible)'
}
if ($Password.Length -eq 0) { throw 'Mot de passe vide : relance et saisis un mot de passe conforme à la politique du domaine.' }
. "$PSScriptRoot\..\src\New-LabUsers.ps1"
. "$PSScriptRoot\..\src\Test-KerberosAesCrossRealm.ps1"

# Tout se fait sur CE DC : par le nom du domaine, une commande pourrait viser l'autre DC et lire un état pas encore répliqué.
$dc = $env:COMPUTERNAME

# 1) Peupler le domaine LOCAL (clés AES générées car DFL >= 2008).
New-LabUsers -Count $Count -Prefix $Prefix -Password $Password -Server $dc

if ($Role -eq 'Target') {
    # 2) Simuler l'état « migré ADMT » : on remet le hash NT SEUL, ce qui EFFACE l'AES
    #    (RC4_ONLY). C'est l'étape du §6.2 de la méthode.
    #    NB : vérifie les paramètres de Set-SamAccountPasswordHash sur ta version de DSInternals
    #    (Get-Help Set-SamAccountPasswordHash) ; c'est la commande qui a servi à créer cet état.
    $ntHex = ConvertTo-NTHash $Password
    $nb    = (Get-ADDomain -Server $dc).NetBIOSName
    $ou    = "OU=LabUsers,$((Get-ADDomain -Server $dc).DistinguishedName)"
    Write-Host "Création de l'état RC4_ONLY sur les comptes cible..." -ForegroundColor Cyan
    Get-ADUser -Filter * -SearchBase $ou -Server $dc | ForEach-Object {
        Set-SamAccountPasswordHash -SamAccountName $_.SamAccountName -Domain $nb -NTHash $ntHex -Server $dc
    }
    Write-Host "Fait. Les comptes cible doivent afficher RC4_ONLY." -ForegroundColor Yellow
}

# 3) Contrôle témoin sur le premier compte.
$witness = '{0}{1:D7}' -f $Prefix, 1
Write-Host "`nTémoin ($witness) :" -ForegroundColor Cyan
Show-KeyState -Sam $witness -Server $dc
#   Source attendu : AES_OK, sel OLD.LOCAL$witness
#   Cible  attendu : RC4_ONLY
