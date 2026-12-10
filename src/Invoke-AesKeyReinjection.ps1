<#
=====================================================================
 Invoke-AesKeyReinjection.ps1   (v4)
=====================================================================
 Réinjecte en masse les clés Kerberos AES source -> cible, hors ligne,
 sel d'origine préservé, SANS reset ni action utilisateur.

 RÈGLE DE BASE (v4)
 ------------------
 Un compte n'est écrit que si son hash NT est IDENTIQUE dans la source et dans
 la cible, c'est-à-dire si le mot de passe n'a pas changé depuis la migration.
 Sinon, recopier les secrets source remettrait l'ANCIEN mot de passe. Cette règle
 protège aussi d'un homonyme : deux personnes différentes avec le même sAMAccountName.

 Classement (colonne Scenario du journal) :
   C_Reinject       AES dans la source, même hash NT, pas d'AES dans la cible -> écrit
   MdpDifferent     hash NT différent : jamais écrit
   DejaAES          même hash NT, la cible a déjà ses clés AES : rien à faire
   B_PasswordEvent  pas d'AES dans la source : rien à copier
   SelfHealing      compte machine / gMSA / approbation (nom en $)
   Exclu            compte intégré (RID < 1000, côté source OU cible), krbtgt*, -ExcludeSam
   AbsentCible      pas de compte de ce nom dans la cible

 Architecture :
   INDEX   : lecture de la CIBLE (nom -> hash NT, AES présent, pwdLastSet).
   PASSE 1 : lecture de la SOURCE, classement, collecte des comptes C.
   PASSE 2 : collecte | Set-ADDBAccountPasswordHash (une seule ouverture de la cible ;
             un appel par compte rouvrirait la base à chaque fois : coût en O(N²)).

 EFFETS DE BORD de Set-ADDBAccountPasswordHash sur chaque compte ÉCRIT (inévitables) :
   - pwdLastSet passe à la date de l'écriture : l'âge du mot de passe repart de zéro et
     « l'utilisateur doit changer son mot de passe » est levé. La valeur d'avant est
     gardée dans le journal (colonne CiblePwdLastSet ; vide = changement exigé).
   - l'historique des mots de passe du compte est réduit au mot de passe courant.

 -Limit <n>     : n'écrit que les n premiers comptes C (test de montée en charge).
 -BatchSize <n> : écrit par lots pendant la passe 1 (RAM plafonnée).

 DISCIPLINE PROD : on écrit dans une COPIE hors ligne (IFM) ou dans la base d'un DC dont
 NTDS est ARRÊTÉ, jamais dans une base en service (garde-fou registre). Voir docs/METHOD.md §9.
 Secrets = chiffrés/isolés/détruits après usage.

 Dépendance : DSInternals. PowerShell 5.1.
=====================================================================
#>
#Requires -Version 5.1

function Invoke-AesKeyReinjection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $SourceDatabasePath,
        [Parameter(Mandatory)]          $SourceBootKey,
        [Parameter(Mandatory)] [string] $TargetDatabasePath,
        [Parameter(Mandatory)]          $TargetBootKey,
        [string[]] $ExcludeSam = @(),
        [switch]   $Execute,
        [ValidateRange(0, [int]::MaxValue)]
        [int]      $Limit = 0,                 # 0 = tous ; sinon n'écrit que les N premiers C (exclusif avec -BatchSize)
        [ValidateRange(0, [int]::MaxValue)]
        [int]      $BatchSize = 0,             # 0 = une seule écriture finale (RAM = tout le lot C) ; >0 = écriture par lots (RAM plafonnée)
        [int]      $ProgressEvery = 1000,
        [string]   $LogCsv = ".\reinjection-$(Get-Date -Format yyyyMMdd-HHmmss).csv"
    )
    # Toute erreur arrête la fonction : une base illisible ne doit jamais passer pour une base vide.
    $ErrorActionPreference = 'Stop'
    Import-Module DSInternals
    if ($BatchSize -gt 0 -and $Limit -gt 0) { throw "Utilise -Limit OU -BatchSize, pas les deux (le batching écrit en continu)." }

    # Chemins absolus, résolus depuis le dossier courant de PowerShell ([IO.Path] seul utiliserait
    # celui du processus : un chemin relatif contournerait le garde-fou ci-dessous).
    $resolve = { param($p) [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p)) }
    $SourceDatabasePath = & $resolve $SourceDatabasePath
    $TargetDatabasePath = & $resolve $TargetDatabasePath
    $LogCsv             = & $resolve $LogCsv
    foreach ($f in $SourceDatabasePath, $TargetDatabasePath) {
        if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "Base introuvable : $f" }
    }
    if ($SourceDatabasePath -ieq $TargetDatabasePath) { throw "La source et la cible sont le même fichier : $SourceDatabasePath" }
    if (-not (Test-Path -LiteralPath (Split-Path $LogCsv -Parent) -PathType Container)) { throw "Dossier du journal introuvable : $(Split-Path $LogCsv -Parent)" }

    # --- Garde-fou : jamais la base VIVANTE d'un DC en service (chemin réel lu au registre) ---
    if ($Execute) {
        $ntds = Get-Service NTDS -ErrorAction SilentlyContinue
        if ($ntds -and $ntds.Status -ne 'Stopped') {
            $liveDb = $null
            try { $liveDb = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters' -Name 'DSA Database file').'DSA Database file' } catch { }
            if ($liveDb -and $TargetDatabasePath -ieq [IO.Path]::GetFullPath($liveDb)) {
                throw ("REFUS : TargetDatabasePath est la base VIVANTE du DC (NTDS en service : {0}). Écris dans une COPIE hors ligne, ou arrête NTDS." -f $liveDb)
            }
        }
    }

    # RID = dernière sous-autorité du SID. SID illisible -> 0, donc compte exclu (on échoue du côté sûr).
    function Get-Rid($Account) {
        try { $v = $Account.Sid.Value; [long]$v.Substring($v.LastIndexOf('-') + 1) } catch { 0 }
    }
    function Test-HasAes($Account) {
        $kn = $null
        try { $kn = $Account.SupplementalCredentials.KerberosNew } catch { }
        [bool]($kn -and @($kn.Credentials | Where-Object { "$($_.KeyType)" -match 'AES' }).Count)
    }

    # --- Index de la CIBLE (en mémoire seulement : le hash NT n'est jamais affiché ni journalisé) ---
    Write-Host "Lecture de l'index des comptes cibles..." -ForegroundColor Cyan
    $ic = [StringComparer]::OrdinalIgnoreCase
    $targetHash    = New-Object 'System.Collections.Generic.Dictionary[string,string]' $ic
    $targetPwdSet  = New-Object 'System.Collections.Generic.Dictionary[string,string]' $ic
    $targetAes     = New-Object 'System.Collections.Generic.HashSet[string]' $ic
    $targetBuiltin = New-Object 'System.Collections.Generic.HashSet[string]' $ic
    Get-ADDBAccount -All -DatabasePath $TargetDatabasePath -BootKey $TargetBootKey | ForEach-Object {
        $n = $_.SamAccountName
        $targetHash[$n]   = if ($_.NTHash) { [Convert]::ToBase64String($_.NTHash) } else { '' }
        $targetPwdSet[$n] = if ($_.PasswordLastSet) { ([datetime]$_.PasswordLastSet).ToString('s') } else { '' }
        if (Test-HasAes $_)          { [void]$targetAes.Add($n) }
        if ((Get-Rid $_) -lt 1000)   { [void]$targetBuiltin.Add($n) }
    }
    Write-Host ("  {0} comptes dans la cible." -f $targetHash.Count) -ForegroundColor DarkCyan
    if ($targetHash.Count -eq 0) { throw "Aucun compte lu dans la base cible : $TargetDatabasePath" }

    $log     = [System.Collections.Generic.List[object]]::new()
    $pending = [System.Collections.Generic.List[object]]::new()
    $counts  = [ordered]@{ C=0; MdpDifferent=0; DejaAES=0; B=0; Self=0; Excl=0; Absent=0; Ecrits=0; Err=0 }
    $errors  = [System.Collections.Generic.List[string]]::new()

    # Écrit un lot et met à jour la ligne de journal de CHAQUE compte selon ce qui s'est passé.
    # Set-ADDBAccountPasswordHash traite les comptes un par un, une transaction chacun, et s'arrête
    # à la première erreur : les comptes envoyés avant sont écrits, les suivants ne le sont pas.
    function Write-Batch($Batch) {
        $state = @{ Sent = 0 }
        try {
            $Batch | ForEach-Object {
                $state.Sent++
                if ($ProgressEvery -and ($state.Sent % $ProgressEvery -eq 0)) { Write-Host ("  ... {0} / {1} envoyés" -f $state.Sent, $Batch.Count) -ForegroundColor DarkGray }
                $_.Keys
            } | Set-ADDBAccountPasswordHash -DatabasePath $TargetDatabasePath -BootKey $TargetBootKey -Force
            foreach ($p in $Batch) { $p.Row.Action = 'réinjecté' }
            $counts.Ecrits += $Batch.Count
        }
        catch {
            $ok = [math]::Max(0, $state.Sent - 1)
            for ($i = 0; $i -lt $ok; $i++) { $Batch[$i].Row.Action = 'réinjecté' }
            $counts.Ecrits += $ok
            $counts.Err++
            $who = '(ouverture de la base cible)'
            if ($state.Sent) { $who = $Batch[$ok].Row.Sam; $Batch[$ok].Row.Action = 'ERREUR d écriture' }
            $errors.Add("$who : $($_.Exception.Message)")
            throw "Écriture interrompue sur $who : $($_.Exception.Message)"
        }
    }

    $seen = 0
    try {
        # =============================================================
        # PASSE 1 : parcourir la SOURCE, classer, collecter les C.
        # =============================================================
        Write-Host "PASSE 1 - parcours des comptes source..." -ForegroundColor Cyan
        Get-ADDBAccount -All -DatabasePath $SourceDatabasePath -BootKey $SourceBootKey | ForEach-Object {
            $a = $_; $sam = $a.SamAccountName; $seen++
            if ($ProgressEvery -and ($seen % $ProgressEvery -eq 0)) { Write-Host ("  ... {0} comptes source parcourus" -f $seen) -ForegroundColor DarkGray }

            $hasAes    = Test-HasAes $a
            $isMachine = ("$($a.SamAccountType)" -match 'Computer|Trust') -or ($sam -like '*$')
            $inTarget  = $targetHash.ContainsKey($sam)
            $sameHash  = $inTarget -and $a.NTHash -and ($targetHash[$sam] -ceq [Convert]::ToBase64String($a.NTHash))

            $eligible = $false
            # RID < 1000 = compte INTÉGRÉ (Administrateur 500, Invité 501, krbtgt 502...) : jamais réinjecté. On ne
            # remplace pas l'admin ou le krbtgt cible par celui de la source, et leur sel est atypique.
            if     ((Get-Rid $a) -lt 1000)           { $scenario='Exclu';           $action='ignoré (RID<1000, intégré)'; $counts.Excl++ }
            elseif ($targetBuiltin.Contains($sam))   { $scenario='Exclu';           $action='ignoré (compte intégré côté cible)'; $counts.Excl++ }
            elseif ($ExcludeSam -contains $sam -or $sam -eq 'krbtgt' -or $sam -like 'krbtgt_*') { $scenario='Exclu'; $action='ignoré'; $counts.Excl++ }
            elseif ($isMachine)                      { $scenario='SelfHealing';     $action='ignoré (machine)'; $counts.Self++ }
            elseif (-not $inTarget)                  { $scenario='AbsentCible';     $action='ignoré (hors cible)'; $counts.Absent++ }
            elseif (-not $sameHash) {
                $scenario='MdpDifferent'; $counts.MdpDifferent++
                $action = if ($targetAes.Contains($sam)) { 'ignoré (mot de passe différent ; la cible a déjà ses clés AES)' }
                          else                           { 'ignoré (mot de passe différent ; cible sans AES : événement mot de passe requis)' }
            }
            elseif ($targetAes.Contains($sam))       { $scenario='DejaAES';         $action='ignoré (la cible a déjà ses clés AES)'; $counts.DejaAES++ }
            elseif (-not $hasAes)                    { $scenario='B_PasswordEvent'; $action='ignoré (pas d AES source)'; $counts.B++ }
            else {
                $scenario='C_Reinject'; $counts.C++; $eligible = $true
                $action = if ($Limit -gt 0 -and $counts.C -gt $Limit) { $eligible = $false; "non écrit (au-delà de -Limit $Limit)" }
                          elseif ($Execute)                           { 'non écrit (interrompu)' }   # remplacé par « réinjecté » après l'écriture
                          else                                        { '(dry-run) à réinjecter' }
            }
            $row = [pscustomobject]@{
                Sam = $sam; Scenario = $scenario; Action = $action; SourceHasAES = $hasAes
                CiblePwdLastSet = $(if ($inTarget) { $targetPwdSet[$sam] } else { '' })
            }
            $log.Add($row)

            if ($Execute -and $eligible) {
                # Keys = objet MINIMAL : uniquement les propriétés qui se lient aux paramètres du cmdlet.
                $pending.Add([pscustomobject]@{
                    Row  = $row
                    Keys = [pscustomobject]@{ SamAccountName = $sam; NTHash = $a.NTHash; SupplementalCredentials = $a.SupplementalCredentials }
                })
                if ($BatchSize -gt 0 -and $pending.Count -ge $BatchSize) {
                    Write-Batch $pending
                    $pending.Clear()
                    Write-Host ("  [lot] {0} comptes écrits (RAM libérée)" -f $counts.Ecrits) -ForegroundColor DarkGray
                }
            }
        }
        Write-Host ("PASSE 1 terminée : {0} comptes source, {1} éligibles C." -f $seen, $counts.C) -ForegroundColor DarkCyan

        # =============================================================
        # PASSE 2 : écriture (tout le lot, ou le reliquat en mode -BatchSize).
        # =============================================================
        if ($pending.Count) {
            Write-Host ("PASSE 2 - écriture PIPELINE de {0} comptes (une seule ouverture de la base cible)..." -f $pending.Count) -ForegroundColor Cyan
            Write-Batch $pending
            Write-Host ("PASSE 2 terminée : {0} comptes écrits." -f $counts.Ecrits) -ForegroundColor DarkCyan
        }
    }
    finally {
        # Journal et bilan même en cas d'interruption : on doit savoir ce qui a été écrit.
        $log | Export-Csv -NoTypeInformation -Encoding UTF8 -Path $LogCsv

        Write-Host "`n===== Bilan réinjection AES =====" -ForegroundColor Cyan
        Write-Host ("  C_Reinject (éligibles)         : {0}" -f $counts.C) -ForegroundColor Green
        Write-Host ("  MdpDifferent (jamais écrits)   : {0}" -f $counts.MdpDifferent) -ForegroundColor Yellow
        Write-Host ("  DejaAES (rien à faire)         : {0}" -f $counts.DejaAES)
        Write-Host ("  B_PasswordEvent (sans AES src) : {0}" -f $counts.B) -ForegroundColor Yellow
        Write-Host ("  SelfHealing (machines)         : {0}" -f $counts.Self)
        Write-Host ("  Exclus                         : {0}" -f $counts.Excl)
        Write-Host ("  Absents de la cible            : {0}" -f $counts.Absent)
        if ($Execute) { Write-Host ("  ÉCRITS dans la cible           : {0}" -f $counts.Ecrits) -ForegroundColor Green }
        Write-Host ("  Journal : {0}" -f $LogCsv) -ForegroundColor DarkCyan
        if ($errors.Count) {
            $errTxt = [IO.Path]::ChangeExtension($LogCsv, 'errors.txt')
            $errors | Set-Content -Encoding UTF8 -Path $errTxt
            Write-Host ("  INTERROMPU : {0}" -f $errors[0]) -ForegroundColor Red
            Write-Host  "  Les comptes marqués « réinjecté » dans le journal sont écrits, pas les autres. Corrige la cause" -ForegroundColor Red
            Write-Host  "  puis relance : les comptes déjà écrits seront classés DejaAES (ou écarte le compte avec -ExcludeSam)." -ForegroundColor Red
        }
    }
    if (-not $Execute) { Write-Host "`n  DRY-RUN : rien écrit. Relance avec -Execute (et -Limit 1000 pour un test de temps)." -ForegroundColor Yellow }
    else               { Write-Host "`n  Contrôle : relance en dry-run sur la même cible, les comptes écrits doivent tous passer en DejaAES." -ForegroundColor Yellow }

    [pscustomobject]$counts
}

Write-Host "Fonction chargée : Invoke-AesKeyReinjection v4 (pipeline). Dry-run par défaut ; -Execute [-Limit n | -BatchSize n]." -ForegroundColor Green
