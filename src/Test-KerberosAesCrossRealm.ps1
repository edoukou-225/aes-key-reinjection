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
            Test-KerberosBind -Sam user1   (mot de passe INCHANGE, saisie masquee)
            Get-KerberosLogonVerdict -Sam user1 -> PRE-AUTHENTIFICATION en AES = gagne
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
    # (un compte sans supplementalCredentials est un cas normal : RC4 seul)
    $types = @(); $salt = $null; $kn = $null
    if ($acc.SupplementalCredentials) { $kn = $acc.SupplementalCredentials.KerberosNew }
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

   Refuse un compte integre (RID < 1000), et un compte dont le hash NT differe entre la
   source et la cible (mot de passe change depuis la migration : on remettrait l'ancien).
   Effets de bord sur le compte ecrit : pwdLastSet = maintenant, historique des mots de
   passe reduit au mot de passe courant (comportement de Set-ADDBAccountPasswordHash).
   Arrete NTDS : demande confirmation (-Confirm:$false pour s'en passer, -WhatIf pour simuler).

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
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='High')]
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

    # Comptes integres (RID < 1000 : Administrateur, krbtgt...) : jamais. SID illisible = refus aussi.
    $getRid = { param($a) try { $v = $a.Sid.Value; [long]$v.Substring($v.LastIndexOf('-') + 1) } catch { 0 } }
    if ((& $getRid $SourceAccount) -lt 1000) { throw "REFUS : compte source integre (RID < 1000) ou SID illisible." }

    if (-not $PSCmdlet.ShouldProcess("$Sam dans $TargetDatabasePath", "Arreter NTDS, copier les cles source, redemarrer NTDS")) { return }

    # Services qui dependent de NTDS et tournent actuellement (KDC, DNS, DFSR, IsmServ...).
    # Stop-Service -Force va les arreter aussi ; il faudra les RELANCER (Start-Service NTDS
    # ne redemarre PAS ce qui depend de NTDS, notamment le KDC indispensable au logon).
    $deps = @(Get-Service NTDS -DependentServices | Where-Object { $_.Status -eq 'Running' })
    Write-Host ("Dependants a relancer ensuite : {0}" -f (($deps.Name) -join ', ')) -ForegroundColor DarkCyan

    Write-Host "Arret de NTDS (et de ses dependants)..." -ForegroundColor Cyan
    Stop-Service NTDS -Force -ErrorAction Stop
    try {
        $bk = Get-BootKey -Online
        # Relecture du compte cible base arretee, juste avant d'ecrire.
        $tgt = Get-ADDBAccount -SamAccountName $Sam -DatabasePath $TargetDatabasePath -BootKey $bk -ErrorAction Stop
        if ((& $getRid $tgt) -lt 1000) { throw "REFUS : compte cible integre (RID < 1000) ou SID illisible." }
        if (-not $tgt.NTHash -or [Convert]::ToBase64String($tgt.NTHash) -cne [Convert]::ToBase64String($SourceAccount.NTHash)) {
            throw "REFUS : le hash NT de $Sam differe entre la source et la cible. Le mot de passe a change depuis la migration (ou ce n'est pas la meme personne) : la copie remettrait l'ancien."
        }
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


function Test-KerberosBind {
<#
 .SYNOPSIS
   Ouvre une session LDAP en Kerberos PUR (AuthType.Kerberos), avec le mot de passe donne.
   Aucun repli NTLM possible, contrairement a DirectoryEntry / Negotiate : si ca passe,
   le KDC a accepte le mot de passe. Le TYPE DE CLE utilise se lit ensuite avec
   Get-KerberosLogonVerdict. Renvoie $true / $false.
 .PARAMETER Password  Demande (masque) s'il est omis.
 .PARAMETER Dc        Nom DNS COMPLET du DC (Kerberos ne marche pas avec une adresse IP).
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Sam,
        [SecureString] $Password,
        [string] $Domain = $env:USERDNSDOMAIN,
        [string] $Dc = "$env:COMPUTERNAME.$env:USERDNSDOMAIN"
    )
    Set-StrictMode -Version Latest
    Add-Type -AssemblyName System.DirectoryServices.Protocols
    if (-not $Password) { $Password = Read-Host -AsSecureString "Mot de passe de $Sam" }
    $id   = New-Object System.DirectoryServices.Protocols.LdapDirectoryIdentifier $Dc
    $cred = New-Object System.Net.NetworkCredential $Sam, $Password, $Domain
    $ldap = New-Object System.DirectoryServices.Protocols.LdapConnection $id, $cred, ([System.DirectoryServices.Protocols.AuthType]::Kerberos)
    try {
        $ldap.Bind()
        Write-Host "Bind KERBEROS PUR : OK ($Sam -> $Dc)" -ForegroundColor Green
        $true
    } catch {
        Write-Host "Bind KERBEROS PUR : ECHEC ($Sam -> $Dc) : $($_.Exception.GetBaseException().Message)" -ForegroundColor Red
        $false
    } finally { $ldap.Dispose() }
}


function ConvertFrom-KerberosEvent {
<#
 .SYNOPSIS
   Lit un evenement 4768 / 4771 par ses champs XML (donc quelle que soit la langue de Windows).
   4768 est journalise en succes ET en echec : seul Status = 0x0 est un succes.
   TicketEncryptionType est le chiffrement du TGT, fait avec la cle de krbtgt : il vaut 0x12 meme
   si le compte n'a pas de cle AES. La cle du COMPTE, c'est PreAuthEncryptionType (champ present
   depuis les mises a jour de janvier 2025, WS2016 et suivants).
#>
    param([Parameter(Mandatory)] [xml] $Xml)
    $d = @{}
    foreach ($n in $Xml.Event.EventData.Data) { $d[$n.Name] = $n.InnerText.Trim() }
    $hex = { param($v) if ($v -match '^0x[0-9A-Fa-f]+$') { [Convert]::ToInt64($v, 16) } else { $null } }
    [pscustomobject]@{
        Time         = ([datetime]$Xml.Event.System.TimeCreated.SystemTime).ToLocalTime()
        Id           = [int]"$(if ($Xml.Event.System.EventID -is [string]) { $Xml.Event.System.EventID } else { $Xml.Event.System.EventID.'#text' })"
        Sam          = $d['TargetUserName']
        Status       = & $hex $d['Status']
        PreAuthEtype = & $hex $d['PreAuthEncryptionType']
        TicketEtype  = & $hex $d['TicketEncryptionType']
        Client       = $d['IpAddress']
    }
}


function Get-KerberosLogonVerdict {
<#
 .SYNOPSIS
   Lit le journal Security du DC cible et donne le verdict du DERNIER essai
   d'authentification Kerberos du compte (4768 ou 4771, succes ou echec), et renvoie un objet :
     AES_PROUVE      TGT delivre, pre-authentification faite avec une cle AES du compte
     PAS_AES         TGT delivre, mais pre-authentification RC4/DES
     NON_CONCLUANT   TGT delivre, mais l'evenement ne donne pas le type de la pre-authentification
     ECHEC           demande refusee (voir Status)
     AUCUN           aucun evenement pour ce compte dans la fenetre

   Prerequis : sous-categorie d'audit "Service d'authentification Kerberos" en succes ET
   en echec. Commande independante de la langue, sur le DC :
     auditpol /set /subcategory:"{0CCE9242-69AE-11D9-BED3-505054503030}" /success:enable /failure:enable

 .PARAMETER Sam        Compte teste (ex. user1) : comparaison exacte.
 .PARAMETER Dc         DC cible (defaut : machine locale). Avec plusieurs DC, l'evenement est
                       sur celui qui a servi la demande.
 .PARAMETER MinutesBack Fenetre de recherche (defaut 10 min).
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Sam,
        [string] $Dc = $env:COMPUTERNAME,
        [int]    $MinutesBack = 10
    )
    Set-StrictMode -Version Latest
    $etypeName  = @{ 1='DES-CRC'; 3='DES-MD5'; 17='AES128'; 18='AES256'; 23='RC4' }
    $statusName = @{ 0x6='compte inconnu'; 0xC='restriction d ouverture de session'; 0xE='aucun type de chiffrement commun : le compte n a pas de cle utilisable'
                     0x12='compte desactive, verrouille ou expire'; 0x17='mot de passe expire ou a changer (la cle, elle, a ete acceptee)'
                     0x18='pre-authentification refusee : mauvais mot de passe, ou cle ne correspondant pas au mot de passe'; 0x25='horloges decalees' }
    $name = { param($e) if ($null -eq $e) { '?' } elseif ($e -in 1,3,17,18,23) { $etypeName[[int]$e] } else { '0x{0:X}' -f $e } }

    $filter = @{ LogName='Security'; Id=4768,4771; StartTime=(Get-Date).AddMinutes(-$MinutesBack) }
    try { $raw = @(Get-WinEvent -ComputerName $Dc -FilterHashtable $filter -ErrorAction Stop) }
    catch {
        # "Aucun evenement" n'est pas une erreur ; acces refuse ou DC injoignable, si.
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { throw }
        $raw = @()
    }
    $last = $raw | ForEach-Object { ConvertFrom-KerberosEvent -Xml $_.ToXml() } |
            Where-Object { ($_.Sam -split '@')[0] -ieq $Sam } |
            Sort-Object Time | Select-Object -Last 1

    Write-Host "`n=== Verdict Kerberos pour $Sam sur $Dc ===" -ForegroundColor Cyan
    if (-not $last) {
        Write-Host "  Aucun evenement 4768/4771 pour ce compte dans les $MinutesBack dernieres minutes." -ForegroundColor DarkYellow
        Write-Host "  Refais un logon, verifie l'audit Kerberos (succes ET echec), regarde les autres DC, ou elargis -MinutesBack." -ForegroundColor DarkYellow
        return [pscustomobject]@{ Sam=$Sam; Verdict='AUCUN'; Time=$null; Id=$null; Status=$null; PreAuthEtype=$null; TicketEtype=$null }
    }

    $pre = & $name $last.PreAuthEtype
    $verdict = if     ($last.Id -ne 4768 -or $last.Status -ne 0) { 'ECHEC' }
               elseif ($last.PreAuthEtype -in 17, 18)            { 'AES_PROUVE' }
               elseif ($last.PreAuthEtype -in 1, 3, 23)            { 'PAS_AES' }
               else                                              { 'NON_CONCLUANT' }

    Write-Host ("  Dernier essai : {0:s}, evenement {1}, Status 0x{2:X}" -f $last.Time, $last.Id, $last.Status)
    switch ($verdict) {
        'AES_PROUVE' { Write-Host "  TGT delivre, pre-authentification en $pre -> la cle AES du compte a servi et correspond au mot de passe." -ForegroundColor Green }
        'PAS_AES'    { Write-Host "  TGT delivre, mais pre-authentification en $pre -> la cle AES du compte n'a PAS servi." -ForegroundColor Yellow }
        'NON_CONCLUANT' {
            Write-Host "  TGT delivre, mais l'evenement ne donne pas le type de la pre-authentification (DC pas a jour ?)." -ForegroundColor Yellow
            Write-Host "  Le type du TICKET ($(& $name $last.TicketEtype)) vient de la cle de krbtgt : il ne prouve rien sur le compte." -ForegroundColor Yellow
        }
        'ECHEC' {
            $why = if ($last.Status -in @($statusName.Keys)) { $statusName[[int]$last.Status] } else { 'voir RFC 4120 / documentation de l evenement' }
            Write-Host "  Demande REFUSEE : $why." -ForegroundColor Red
        }
    }
    [pscustomobject]@{ Sam=$Sam; Verdict=$verdict; Time=$last.Time; Id=$last.Id; Status=('0x{0:X}' -f $last.Status); PreAuthEtype=$pre; TicketEtype=(& $name $last.TicketEtype) }
}

Write-Host "Fonctions chargees : Show-KeyState, Invoke-OfflineKeyCopy, Test-KerberosBind, Get-KerberosLogonVerdict" -ForegroundColor Green
