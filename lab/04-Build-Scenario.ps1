<#
  Lab de rejeu — Etape 4 : construire un scenario COMPLET et realiste, avec les
  deux populations que l'outil distingue :

    - Population C (recuperable) : AES present dans la source  -> sera reinjectee.
    - Population B (irreductible) : PAS d'AES meme dans la source (comptes dormants)
                                    -> rien a copier, laissee au scenario "evenement mot de passe".

  A executer DEUX fois : -Role Source sur le DC source, -Role Target sur le DC cible.
  Prefixes/OU distincts (c* dans OU=LabC, b* dans OU=LabB) pour ne rien melanger
  avec d'eventuels comptes existants.

  Dependances : src\New-LabUsers.ps1, src\Test-KerberosAesCrossRealm.ps1, module DSInternals.
#>
#Requires -RunAsAdministrator
#Requires -Version 5.1
param(
    [Parameter(Mandatory)][ValidateSet('Source','Target')][string] $Role,
    [int]    $CountC   = 500,            # population C (recuperable)
    [int]    $CountB   = 100,            # population B (irreductible)
    # Mot de passe des comptes de labo : jamais en dur, demande (masque) s'il est omis.
    # Il doit etre IDENTIQUE cote Source et cote Target (sinon la preuve de logon echoue).
    [SecureString] $Password
)
$ErrorActionPreference = 'Stop'
Import-Module DSInternals -ErrorAction Stop
. "$PSScriptRoot\..\src\New-LabUsers.ps1"
. "$PSScriptRoot\..\src\Test-KerberosAesCrossRealm.ps1"

if (-not $Password -or $Password.Length -eq 0) {
    $Password = Read-Host -AsSecureString 'Mot de passe des comptes de labo (le MEME dans la source et la cible)'
}
if ($Password.Length -eq 0) { throw 'Mot de passe vide : relance et saisis un mot de passe conforme a la politique du domaine.' }

$dn = (Get-ADDomain).DistinguishedName
$nb = (Get-ADDomain).NetBIOSName
$nt = ConvertTo-NTHash $Password

function Remove-LabAesKey([string]$Ou) {
    # Remet le hash NT seul -> efface l'AES (etat RC4_ONLY). C'est l'etape du SS6.2.
    Get-ADUser -Filter * -SearchBase "OU=$Ou,$dn" -ErrorAction SilentlyContinue | ForEach-Object {
        Set-SamAccountPasswordHash -SamAccountName $_.SamAccountName -Domain $nb -NTHash $nt
    }
}

# 1) Peupler les deux populations (clés AES générées au passage, DFL >= 2008)
New-LabUsers -Count $CountC -Prefix 'c' -OUName 'LabC' -Password $Password
New-LabUsers -Count $CountB -Prefix 'b' -OUName 'LabB' -Password $Password

if ($Role -eq 'Source') {
    # Dans la SOURCE : on prive la population B de son AES (simule des dormants sans AES).
    Write-Host "Source : population B ramenee a RC4 (pas d'AES a copier)..." -ForegroundColor Cyan
    Remove-LabAesKey 'LabB'
}
if ($Role -eq 'Target') {
    # Dans la CIBLE : tout en RC4_ONLY (etat "migre ADMT"), C ET B.
    Write-Host "Cible : populations C et B ramenees a RC4_ONLY (etat migre)..." -ForegroundColor Cyan
    Remove-LabAesKey 'LabC'
    Remove-LabAesKey 'LabB'
}

# 2) Temoins
Write-Host "`n--- Temoins ($Role) ---" -ForegroundColor Cyan
Show-KeyState -Sam 'c0000001'    # Source: AES_OK/sel OLD.LOCAL ; Cible: RC4_ONLY
Show-KeyState -Sam 'b0000001'    # Source: RC4_ONLY (prive d'AES) ; Cible: RC4_ONLY

<#
  Apres injection (sur la cible) :
    - c* : AES_OK, sel de la SOURCE            -> population C reinjectee
    - b* : reste RC4_ONLY, classee B_PasswordEvent (rien a copier) -> laissee telle quelle
  Le bilan de l'injecteur doit montrer :  C_Reinject = CountC , B_PasswordEvent = CountB.
#>
