<#
=====================================================================
 Test-KerberosAesCrossRealm.ps1
=====================================================================
 BUT
 ---
 Prouver (ou infirmer) UNE seule chose, la seule qui reste en suspens :

   Peut-on copier les cles Kerberos AES d'un compte, d'un domaine SOURCE
   vers un domaine CIBLE de NOM DIFFERENT (realm renomme), HORS LIGNE,
   SANS que l'utilisateur change son mot de passe, et obtenir ensuite une
   authentification AES qui fonctionne cote cible ?

 Tout le reste de l'analyse est deja tranche :
   - On ne FABRIQUE pas d'AES depuis un hash NT (impossible). On ne fait
     que DEPLACER des cles AES qui existent deja dans la source.
   - Le "writer" existe : Set-ADDBAccountPasswordHash -SupplementalCredentials
     ecrit les cles Kerberos (AES + sel) dans une base ntds.dit hors ligne.
   - Le point non prouve = le SEL. Les cles AES sont salees avec le nom du
     realm. Si le domaine est renomme, le sel change. Question : le KDC
     cible va-t-il ADVERTISER le sel SOURCE qu'on a copie, pour que le mot
     de passe inchange derive bien la cle copiee ? C'est ce test qui tranche.

 DEPENDANCE
 ----------
   Module DSInternals (https://github.com/MichaelGrafnetter/DSInternals)
   PowerShell 5.1 de preference.

 AVERTISSEMENT
 -------------
   Lab ISOLE uniquement. La fonction d'injection ARRETE le service NTDS du
   DC cible pendant quelques secondes (ecriture hors ligne), puis le
   redemarre. Ne jamais lancer en production.

 MARCHE A SUIVRE (resume - detail dans le message qui accompagne ce fichier)
   Phase 1  Show-KeyState   (source)  -> doit montrer AES + sel OLD.REALM...
            creer l'etat "migre" cote cible (RC4 seul)
            Show-KeyState   (cible)   -> doit montrer RC4_ONLY
   Phase 2  $src = Get-ADReplAccount -SamAccountName user1 -Server <dc-source>
            Invoke-OfflineKeyCopy -SourceAccount $src -Sam user1
            Show-KeyState   (cible)   -> doit MAINTENANT montrer AES + sel OLD.REALM
   Phase 3  forcer l'AES (msDS-SupportedEncryptionTypes = 0x18)
            tenter un logon avec le mot de passe INCHANGE
            Get-KerberosLogonVerdict -> AES = gagne / echec preauth = perdu
=====================================================================
#>

#Requires -Version 5.1
# Set-StrictMode est pose DANS chaque fonction : au niveau du script, il s'appliquerait
# a toute la session de qui charge ce fichier avec '. .\Test-KerberosAesCrossRealm.ps1'.


function Show-KeyState {
<#
 .SYNOPSIS
   Affiche l'etat REEL des cles Kerberos d'un compte : AES256/AES128/RC4
   presents ou non, et surtout le SEL stocke. Lecture seule.
 .PARAMETER Sam
   SamAccountName du compte (ex. user1).
 .PARAMETER Server
   DC a interroger en ligne (mode par defaut, via la replication = droits DCSync).
 .PARAMETER DatabasePath / BootKeyHex
   Pour lire une base ntds.dit hors ligne a la place (mode Offline).
#>
    [CmdletBinding(DefaultParameterSetName='Online')]
    param(
        [Parameter(Mandatory)] [string] $Sam,
        [Parameter(ParameterSetName='Online')]  [string] $Server = $env:USERDNSDOMAIN,
        # Identifiants du domaine SOURCE si c'est une foret separee sans approbation.
        [Parameter(ParameterSetName='Online')]  [pscredential] $Credential = $null,
        [Parameter(Mandatory,ParameterSetName='Offline')] [string] $DatabasePath,
        [Parameter(Mandatory,ParameterSetName='Offline')] [string] $BootKeyHex
    )
    Set-StrictMode -Version Latest
    Import-Module DSInternals -ErrorAction Stop

    $acc = if ($PSCmdlet.ParameterSetName -eq 'Online') {
        $p = @{ SamAccountName = $Sam; Server = $Server }
        if ($Credential) { $p['Credential'] = $Credential }
        Get-ADReplAccount @p
    } else {
        Get-ADDBAccount -SamAccountName $Sam -DatabasePath $DatabasePath -BootKey $BootKeyHex
    }
    if (-not $acc) { Write-Warning "Compte '$Sam' introuvable."; return }

    # Lecture des cles Kerberos "nouvelles" (AES) + du sel par defaut
    $types = @(); $salt = $null
    $kn = $acc.SupplementalCredentials.KerberosNew
    if ($kn) {
        if ($kn.Credentials) { $types = @($kn.Credentials | ForEach-Object { "$($_.KeyType)" }) }
        $salt = $kn.DefaultSalt
        if (-not $salt -and ($kn.PSObject.Properties.Name -contains 'Salt')) { $salt = $kn.Salt }
    }
    $hasAes256 = [bool]@($types | Where-Object { $_ -match 'AES256' }).Count
    $hasAes128 = [bool]@($types | Where-Object { $_ -match 'AES128' }).Count
    $hasNt     = [bool]$acc.NTHash

    $status = if ($hasAes256 -or $hasAes128) { 'AES_OK' }
              elseif ($hasNt)                { 'RC4_ONLY' }   # <- l'etat "migre ADMT" a remedier
              else                           { 'NO_SECRET' }

    $color = switch ($status) { 'AES_OK' {'Green'} 'RC4_ONLY' {'Yellow'} default {'Red'} }
    Write-Host ("[{0}]  etat = {1}" -f $Sam, $status) -ForegroundColor $color
    Write-Host ("   NT/RC4 : {0}   AES256 : {1}   AES128 : {2}" -f $hasNt,$hasAes256,$hasAes128)
    Write-Host ("   Sel Kerberos : {0}" -f ($(if ($salt) { $salt } else { '(aucun)' })))
    Write-Host ("   Cles stockees : {0}" -f ($types -join ', '))

    [pscustomobject]@{
        Sam=$Sam; Status=$status; HasNT=$hasNt
        HasAES256=$hasAes256; HasAES128=$hasAes128
        Salt=$salt; StoredKeys=($types -join ',')
    }
}


function Invoke-OfflineKeyCopy {
<#
 .SYNOPSIS
   LE COEUR DU TEST. Copie les cles Kerberos (AES + sel) d'un compte SOURCE
   dans la base ntds.dit du DC CIBLE, hors ligne, SANS mot de passe.

   Mecanique :
     1. arrete le service NTDS du DC cible (la base se libere) ;
     2. ecrit, via Set-ADDBAccountPasswordHash, le hash NT ET la structure
        supplementalCredentials de la source (les octets des cles AES et le
        SEL voyagent tels quels - le cmdlet n'a pas le clair, il ne peut donc
        rien recalculer) ;
     3. redemarre NTDS (dans un finally : meme en cas d'erreur, le DC repart).

 .PARAMETER SourceAccount
   L'objet compte SOURCE deja lu, ex. :
     $src = Get-ADReplAccount -SamAccountName user1 -Server dc-src.old.lab
   (a lire AVANT d'appeler cette fonction, pendant que la source est en ligne).

 .PARAMETER Sam
   SamAccountName du compte CIBLE a ecrire (le meme utilisateur, ex. user1).

 .PARAMETER TargetDatabasePath
   Chemin du ntds.dit du DC cible. Defaut : C:\Windows\NTDS\ntds.dit
   (= on travaille sur la base vivante du DC, service arrete le temps de l'ecriture).
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $SourceAccount,
        [Parameter(Mandatory)] [string] $Sam,
        [string] $TargetDatabasePath   # vide => auto-detection du chemin reel de ntds.dit (C:, E:, ...)
    )
    Set-StrictMode -Version Latest
    Import-Module DSInternals -ErrorAction Stop

    # Detecte le chemin reel de la base dans le registre si non fourni (quel que soit le disque).
    if (-not $TargetDatabasePath) {
        try {
            $TargetDatabasePath = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters' `
                                    -Name 'DSA Database file' -ErrorAction Stop).'DSA Database file'
            Write-Host ("Base cible detectee : {0}" -f $TargetDatabasePath) -ForegroundColor DarkCyan
        } catch {
            throw "Chemin de ntds.dit introuvable dans le registre. Passe -TargetDatabasePath explicitement (ex. E:\NTDS\ntds.dit)."
        }
    }

    if (-not $SourceAccount.NTHash) { throw "L'objet source n'a pas de NTHash (lecture faite sans droits de replication ?)." }
    if (-not $SourceAccount.SupplementalCredentials) { throw "L'objet source n'a pas de SupplementalCredentials." }

    # Services qui dependent de NTDS et tournent actuellement (KDC, DNS, DFSR, IsmServ...).
    # Stop-Service -Force va les arreter aussi ; il faudra les RELANCER (Start-Service NTDS
    # ne redemarre PAS ce qui depend de NTDS, notamment le KDC indispensable au logon).
    $deps = @(Get-Service NTDS -DependentServices | Where-Object { $_.Status -eq 'Running' })
    Write-Host ("Dependants a relancer ensuite : {0}" -f (($deps.Name) -join ', ')) -ForegroundColor DarkCyan

    Write-Host "Arret de NTDS (et de ses dependants)..." -ForegroundColor Cyan
    Stop-Service NTDS -Force -ErrorAction Stop
    try {
        $bk = Get-BootKey -Online
        Write-Host "Ecriture des cles source dans $TargetDatabasePath ..." -ForegroundColor Cyan
        Set-ADDBAccountPasswordHash -SamAccountName $Sam `
            -NTHash                  $SourceAccount.NTHash `
            -SupplementalCredentials $SourceAccount.SupplementalCredentials `
            -DatabasePath            $TargetDatabasePath `
            -BootKey                 $bk `
            -Force -ErrorAction Stop
        Write-Host "Ecriture terminee." -ForegroundColor Green
    }
    finally {
        Write-Host "Redemarrage de NTDS..." -ForegroundColor Cyan
        Start-Service NTDS
        foreach ($d in $deps) {
            if ((Get-Service $d.Name).Status -ne 'Running') {
                Write-Host ("  relance de {0}..." -f $d.Name) -ForegroundColor Cyan
                Start-Service $d.Name -ErrorAction SilentlyContinue
            }
        }
        Write-Host "NTDS et dependants redemarres." -ForegroundColor Green
    }
    Write-Host "Verifie maintenant : Show-KeyState -Sam $Sam -Server <ton-dc-cible>" -ForegroundColor Yellow
    Write-Host "Le compte doit afficher AES_OK avec le SEL de la SOURCE (old realm)." -ForegroundColor Yellow
}


function Get-KerberosLogonVerdict {
<#
 .SYNOPSIS
   Lit le journal Security du DC cible et donne le verdict du dernier essai
   d'authentification Kerberos du compte : quel type de chiffrement a ete
   utilise (AES = gagne), ou echec de pre-authentification (= perdu).

   Prerequis : "Audit Kerberos Authentication Service" en succes ET echec
   sur le DC (par defaut actif en succes sur un DC ; active l'echec si besoin).

 .PARAMETER Sam        Compte teste (ex. user1).
 .PARAMETER Dc         DC cible (defaut : machine locale).
 .PARAMETER MinutesBack Fenetre de recherche (defaut 10 min).
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Sam,
        [string] $Dc = $env:COMPUTERNAME,
        [int]    $MinutesBack = 10
    )
    Set-StrictMode -Version Latest
    $start = (Get-Date).AddMinutes(-$MinutesBack)

    # 4768 = TGT delivre (succes) ; 4771 = echec de pre-authentification Kerberos
    $succ = @(Get-WinEvent -ComputerName $Dc -FilterHashtable @{LogName='Security';Id=4768;StartTime=$start} -ErrorAction SilentlyContinue |
              Where-Object { $_.Message -match [regex]::Escape($Sam) })
    $fail = @(Get-WinEvent -ComputerName $Dc -FilterHashtable @{LogName='Security';Id=4771;StartTime=$start} -ErrorAction SilentlyContinue |
              Where-Object { $_.Message -match [regex]::Escape($Sam) })

    $etypeName = @{ '0x1'='DES-CRC'; '0x3'='DES-MD5'; '0x11'='AES128'; '0x12'='AES256'; '0x17'='RC4' }

    Write-Host "`n=== Verdict Kerberos pour $Sam ===" -ForegroundColor Cyan
    if ($succ.Count) {
        $last = $succ | Sort-Object TimeCreated | Select-Object -Last 1
        $et = if ($last.Message -match 'Ticket Encryption Type:\s*(0x[0-9A-Fa-f]+)') { $Matches[1].ToLower() } `
              elseif ($last.Message -match "chiffrement.*?(0x[0-9A-Fa-f]+)") { $Matches[1].ToLower() } else { '?' }
        $name = if ($etypeName.ContainsKey($et)) { $etypeName[$et] } else { $et }
        if ($name -in 'AES256','AES128') {
            Write-Host ("  TGT delivre en {0}  ->  GAGNE : le sel cross-realm est honore, cle AES copiee valide." -f $name) -ForegroundColor Green
        } else {
            Write-Host ("  TGT delivre en {0}  ->  attention : ce n'est pas de l'AES (RC4 a servi de repli ?)." -f $name) -ForegroundColor Yellow
        }
    }
    elseif ($fail.Count) {
        Write-Host "  Echec de pre-authentification (4771)  ->  PERDU : le KDC n'a pas honore le sel copie." -ForegroundColor Red
        Write-Host "  => en realm renomme, la copie de cle ne suffit pas ; repli sur le scenario B (evenement mot de passe)." -ForegroundColor Red
    }
    else {
        Write-Host "  Aucun evenement 4768/4771 trouve pour $Sam dans les $MinutesBack dernieres minutes." -ForegroundColor DarkYellow
        Write-Host "  Refais un logon, verifie l'audit Kerberos sur le DC, ou elargis -MinutesBack." -ForegroundColor DarkYellow
    }
}

Write-Host "Fonctions chargees : Show-KeyState, Invoke-OfflineKeyCopy, Get-KerberosLogonVerdict" -ForegroundColor Green
