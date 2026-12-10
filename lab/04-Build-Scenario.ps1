<#
  Lab de rejeu — Etape 4 : construire un scenario COMPLET et realiste, avec les
  trois populations que l'outil distingue :

    - Population C (recuperable) : AES present dans la source  -> sera reinjectee.
    - Population B (irreductible) : PAS d'AES meme dans la source (comptes dormants)
                                    -> rien a copier, laissee au scenario "evenement mot de passe".
    - Population P (mot de passe change) : AES present dans la source, mais l'utilisateur a change
                                    son mot de passe dans la cible APRES la migration
                                    -> NE DOIT PAS etre reinjectee (on remettrait l'ancien mot de passe).

  A executer DEUX fois : -Role Source sur le DC source, -Role Target sur le DC cible.
  Prefixes/OU distincts (c* dans OU=LabC, b* dans OU=LabB, p* dans OU=LabP) pour ne rien melanger
  avec d'eventuels comptes existants.

  Dependances : src\New-LabUsers.ps1, src\Test-KerberosAesCrossRealm.ps1, module DSInternals.
#>
#Requires -RunAsAdministrator
#Requires -Version 5.1
param(
    [Parameter(Mandatory)][ValidateSet('Source','Target')][string] $Role,
    [int]    $CountC   = 500,            # population C (recuperable)
    [int]    $CountB   = 100,            # population B (irreductible)
    [int]    $CountP   = 10,             # population P (mot de passe change apres la migration)
    # Mot de passe des comptes de labo : jamais en dur, demande (masque) s'il est omis.
    # Il doit etre IDENTIQUE cote Source et cote Target (sinon la preuve de logon echoue).
    [SecureString] $Password,
    # Role Target seulement : NOUVEAU mot de passe de la population P (different du precedent).
    [SecureString] $NewPassword
)
$ErrorActionPreference = 'Stop'
Import-Module DSInternals -ErrorAction Stop
. "$PSScriptRoot\..\src\New-LabUsers.ps1"
. "$PSScriptRoot\..\src\Test-KerberosAesCrossRealm.ps1"

if (-not $Password -or $Password.Length -eq 0) {
    $Password = Read-Host -AsSecureString 'Mot de passe des comptes de labo (le MEME dans la source et la cible)'
}
if ($Password.Length -eq 0) { throw 'Mot de passe vide : relance et saisis un mot de passe conforme a la politique du domaine.' }
if ($Role -eq 'Target' -and $CountP -gt 0) {
    if (-not $NewPassword -or $NewPassword.Length -eq 0) {
        $NewPassword = Read-Host -AsSecureString 'NOUVEAU mot de passe de la population P (DIFFERENT du premier)'
    }
    if ((ConvertTo-NTHash $NewPassword) -eq (ConvertTo-NTHash $Password)) { throw 'Le nouveau mot de passe de la population P doit etre DIFFERENT du premier.' }
}

# Tout se fait sur CE DC : par le nom du domaine, une commande pourrait viser l'autre DC et lire un etat pas encore replique.
$dc = $env:COMPUTERNAME
$dn = (Get-ADDomain -Server $dc).DistinguishedName
$nb = (Get-ADDomain -Server $dc).NetBIOSName
$nt = ConvertTo-NTHash $Password

function Remove-LabAesKey([string]$Ou) {
    # Remet le hash NT seul -> efface l'AES (etat RC4_ONLY). C'est l'etape du SS6.2.
    Get-ADUser -Filter * -SearchBase "OU=$Ou,$dn" -Server $dc | ForEach-Object {
        Set-SamAccountPasswordHash -SamAccountName $_.SamAccountName -Domain $nb -NTHash $nt -Server $dc
    }
}

# 1) Peupler les populations (clés AES générées au passage, DFL >= 2008)
New-LabUsers -Count $CountC -Prefix 'c' -OUName 'LabC' -Password $Password -Server $dc
New-LabUsers -Count $CountB -Prefix 'b' -OUName 'LabB' -Password $Password -Server $dc
if ($CountP -gt 0) { New-LabUsers -Count $CountP -Prefix 'p' -OUName 'LabP' -Password $Password -Server $dc }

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
    if ($CountP -gt 0) {
        # Population P : migree comme les autres, puis l'utilisateur change son mot de passe dans la cible.
        Write-Host "Cible : population P migree, puis mot de passe change..." -ForegroundColor Cyan
        Remove-LabAesKey 'LabP'
        Get-ADUser -Filter * -SearchBase "OU=LabP,$dn" -Server $dc | Set-ADAccountPassword -Reset -NewPassword $NewPassword -Server $dc
    }
}

# 2) Temoins
Write-Host "`n--- Temoins ($Role) ---" -ForegroundColor Cyan
Show-KeyState -Sam 'c0000001' -Server $dc    # Source: AES_OK/sel OLD.LOCAL ; Cible: RC4_ONLY
Show-KeyState -Sam 'b0000001' -Server $dc    # Source: RC4_ONLY (prive d'AES) ; Cible: RC4_ONLY
if ($CountP -gt 0) { Show-KeyState -Sam 'p0000001' -Server $dc }   # Source: AES_OK/sel OLD.LOCAL ; Cible: AES_OK/sel NEW.LOCAL (nouveau mot de passe)

<#
  Apres injection (sur la cible) :
    - c* : AES_OK, sel de la SOURCE            -> population C reinjectee
    - b* : reste RC4_ONLY, classee B_PasswordEvent (rien a copier) -> laissee telle quelle
    - p* : classee MdpDifferent, intacte       -> seul le NOUVEAU mot de passe fonctionne
  Le bilan de l'injecteur doit montrer :  C_Reinject = CountC , B_PasswordEvent = CountB , MdpDifferent = CountP.
#>
