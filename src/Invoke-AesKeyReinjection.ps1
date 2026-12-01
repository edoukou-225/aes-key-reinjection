<#
=====================================================================
 Invoke-AesKeyReinjection.ps1   (v3 - pipeline)
=====================================================================
 Réinjecte en masse les clés Kerberos AES source -> cible, hors ligne,
 sel d'origine préservé, SANS reset ni action utilisateur.

 CORRECTION DE PERFORMANCE (v3)
 ------------------------------
 v2 appelait Set-ADDBAccountPasswordHash UNE FOIS PAR COMPTE : chaque appel
 rouvrait et rechargeait toute la base cible -> O(N²) (10 000 comptes = ~3 h).
 v3 PIPE tous les comptes dans UN SEUL appel Set-ADDBAccountPasswordHash :
 la base cible n'est ouverte/chargée qu'UNE fois. Les paramètres -SamAccountName,
 -NTHash et -SupplementalCredentials acceptent l'entrée pipeline (ByPropertyName),
 d'où des objets {SamAccountName, NTHash, SupplementalCredentials} pipés tels quels.

 Architecture :
   PASSE 1 : parcourir la SOURCE (une fois), classer, collecter les comptes C
             sous forme d'objets prêts pour le pipeline. La source se ferme.
   PASSE 2 : SOURCE FERMÉE -> $pending | Set-ADDBAccountPasswordHash  (une ouverture cible).

 -Limit <n> : ne traite que les n premiers comptes C (test de montée en charge).

 DISCIPLINE PROD : on écrit dans une COPIE hors ligne (IFM / DC arrêté), jamais
 dans la base vivante d'un DC en service (garde-fou registre). Réintroduction par
 la procédure de restauration AD. Secrets = chiffrés/isolés/détruits après usage.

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
        [int]      $Limit = 0,                 # 0 = tous ; sinon ne traite que les N premiers C (exclusif avec -BatchSize)
        [int]      $BatchSize = 0,             # 0 = une seule écriture finale (RAM = tout le lot C) ; >0 = flush par lots (RAM plafonnée)
        [int]      $ProgressEvery = 1000,
        [string]   $LogCsv = ".\reinjection-$(Get-Date -Format yyyyMMdd-HHmmss).csv"
    )
    Import-Module DSInternals -ErrorAction Stop
    if ($BatchSize -gt 0 -and $Limit -gt 0) { throw "Utilise -Limit OU -BatchSize, pas les deux (le batching écrit en continu)." }

    # --- Garde-fou : jamais la base VIVANTE d'un DC en service (chemin réel lu au registre) ---
    if ($Execute) {
        $ntds = Get-Service NTDS -ErrorAction SilentlyContinue
        if ($ntds -and $ntds.Status -eq 'Running') {
            $liveDb = $null
            try { $liveDb = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters' -Name 'DSA Database file' -ErrorAction Stop).'DSA Database file' } catch { }
            $same = $false
            if ($liveDb) { try { $same = [IO.Path]::GetFullPath($TargetDatabasePath) -ieq [IO.Path]::GetFullPath($liveDb) } catch { $same = ($TargetDatabasePath -ieq $liveDb) } }
            if ($same) { throw ("REFUS : TargetDatabasePath est la base VIVANTE du DC (NTDS en service : {0}). Écris dans une COPIE hors ligne, ou arrête NTDS." -f $liveDb) }
        }
    }

    # --- Index des SamAccountName présents dans la CIBLE ---
    Write-Host "Lecture de l'index des comptes cibles..." -ForegroundColor Cyan
    $targetSam = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    Get-ADDBAccount -All -DatabasePath $TargetDatabasePath -BootKey $TargetBootKey |
        ForEach-Object { [void]$targetSam.Add($_.SamAccountName) }
    Write-Host ("  {0} comptes dans la cible." -f $targetSam.Count) -ForegroundColor DarkCyan

    # =============================================================
    # PASSE 1 : parcourir la SOURCE, classer, collecter les C.
    # =============================================================
    $log     = [System.Collections.Generic.List[object]]::new()
    $pending = [System.Collections.Generic.List[object]]::new()
    $counts  = [ordered]@{ C=0; B=0; Self=0; Excl=0; Absent=0; Err=0 }
    $seen = 0
    $setErrsAll = [System.Collections.Generic.List[object]]::new()
    $written = 0
    # Flush d'un lot vers la base cible. Lit $TargetDatabasePath/$TargetBootKey/$setErrsAll
    # dans la portée parente ; $setErrsAll est muté par référence (pas de réaffectation).
    function Invoke-Flush {
        param($Batch)
        if (-not $Batch -or @($Batch).Count -eq 0) { return 0 }
        $e = $null
        @($Batch) | Set-ADDBAccountPasswordHash -DatabasePath $TargetDatabasePath -BootKey $TargetBootKey -Force -ErrorAction Continue -ErrorVariable e
        if ($e) { $setErrsAll.AddRange(@($e)) }
        return @($Batch).Count
    }

    Write-Host "PASSE 1 - parcours des comptes source..." -ForegroundColor Cyan
    Get-ADDBAccount -All -DatabasePath $SourceDatabasePath -BootKey $SourceBootKey | ForEach-Object {
        $a = $_; $sam = $a.SamAccountName; $seen++
        if ($ProgressEvery -and ($seen % $ProgressEvery -eq 0)) { Write-Host ("  ... {0} comptes source parcourus" -f $seen) -ForegroundColor DarkGray }

        $hasAes = $false; $kn = $null
        try { $kn = $a.SupplementalCredentials.KerberosNew } catch { }
        if ($kn -and $kn.Credentials) { $hasAes = [bool]@($kn.Credentials | Where-Object { "$($_.KeyType)" -match 'AES' }).Count }
        $isMachine = ("$($a.SamAccountType)" -match 'Computer') -or ($sam -like '*$')
        # RID = dernier sous-autorité du SID ; < 1000 => compte INTÉGRÉ (Administrateur 500, Invité 501, krbtgt 502, DefaultAccount 503...).
        # On ne réinjecte JAMAIS ces comptes : sel atypique (basé sur le nom d'hôte) et on ne remplace pas l'admin/brise-glace cible par celui de la source.
        $rid = 999999
        try { $rid = [int]($a.Sid.Value.Substring($a.Sid.Value.LastIndexOf('-') + 1)) } catch { }

        $scenario=''; $action=''
        if     ($rid -lt 1000)                                                              { $scenario='Exclu';           $action='ignoré (RID<1000, intégré)'; $counts.Excl++ }
        elseif ($ExcludeSam -contains $sam -or $sam -eq 'krbtgt' -or $sam -like 'krbtgt_*')  { $scenario='Exclu';           $action='ignoré';              $counts.Excl++ }
        elseif ($isMachine)                                                                 { $scenario='SelfHealing';     $action='ignoré (machine)';    $counts.Self++ }
        elseif (-not $targetSam.Contains($sam))                                             { $scenario='AbsentCible';     $action='ignoré (hors cible)'; $counts.Absent++ }
        elseif (-not $hasAes)                                                               { $scenario='B_PasswordEvent'; $action='ignoré (pas d AES source)'; $counts.B++ }
        else {
            $scenario='C_Reinject'; $counts.C++
            $action = if ($Execute) { 'réinjection (pipeline)' } else { '(dry-run) à réinjecter' }
            if ($Execute) {
                # objet MINIMAL : uniquement les propriétés qui bindent (évite l'ambiguïté de jeu de paramètres)
                $pending.Add([pscustomobject]@{
                    SamAccountName          = $sam
                    NTHash                  = $a.NTHash
                    SupplementalCredentials = $a.SupplementalCredentials
                })
                if ($BatchSize -gt 0 -and $pending.Count -ge $BatchSize) {
                    $written += Invoke-Flush $pending
                    $pending.Clear()
                    Write-Host ("  [lot] {0} comptes écrits (RAM libérée)" -f $written) -ForegroundColor DarkGray
                }
            }
        }
        $log.Add([pscustomobject]@{ Sam=$sam; Scenario=$scenario; Action=$action; SourceHasAES=$hasAes })
    }
    Write-Host ("PASSE 1 terminée : {0} comptes source, {1} éligibles C." -f $seen, $counts.C) -ForegroundColor DarkCyan

    # =============================================================
    # PASSE 2 : écriture.
    #   - mode LOTS (-BatchSize) : le gros a déjà été écrit pendant la passe 1, on flush le reliquat.
    #   - mode PIPELINE (défaut) : une seule ouverture cible, écriture de tout $pending (avec -Limit).
    # =============================================================
    if ($Execute -and $BatchSize -gt 0) {
        if ($pending.Count) { $written += Invoke-Flush $pending; $pending.Clear() }
        $counts.Err = @($setErrsAll).Count
        if ($counts.Err) {
            $errCsv = [IO.Path]::ChangeExtension($LogCsv, $null) + 'errors.txt'
            $setErrsAll | ForEach-Object { "$($_.Exception.Message)" } | Set-Content -Encoding UTF8 -Path $errCsv
            Write-Host ("  {0} erreurs -> {1}" -f $counts.Err, $errCsv) -ForegroundColor Red
        }
        Write-Host ("PASSE 2 (lots de {0}) terminée : {1} écrits, {2} erreurs." -f $BatchSize, ($written - $counts.Err), $counts.Err) -ForegroundColor DarkCyan
    }
    elseif ($Execute -and $pending.Count) {
        $toWrite = if ($Limit -gt 0 -and $Limit -lt $pending.Count) {
            Write-Host ("  -Limit {0} : seuls les {0} premiers comptes C seront écrits (test)." -f $Limit) -ForegroundColor Yellow
            $pending.GetRange(0, $Limit)
        } else { $pending }

        Write-Host ("PASSE 2 - écriture PIPELINE de {0} comptes (une seule ouverture de la base cible)..." -f $toWrite.Count) -ForegroundColor Cyan
        $i = 0
        $setErrs = $null
        $toWrite | ForEach-Object {
            $i++
            if ($ProgressEvery -and ($i % $ProgressEvery -eq 0)) { Write-Host ("  ... {0} / {1} envoyés" -f $i, $toWrite.Count) -ForegroundColor DarkGray }
            $_
        } | Set-ADDBAccountPasswordHash -DatabasePath $TargetDatabasePath -BootKey $TargetBootKey `
                                        -Force -ErrorAction Continue -ErrorVariable setErrs

        $counts.Err = @($setErrs).Count
        if ($counts.Err) {
            $errCsv = [IO.Path]::ChangeExtension($LogCsv, $null) + 'errors.txt'
            $setErrs | ForEach-Object { "$($_.Exception.Message)" } | Set-Content -Encoding UTF8 -Path $errCsv
            Write-Host ("  {0} erreurs -> {1}" -f $counts.Err, $errCsv) -ForegroundColor Red
        }
        Write-Host ("PASSE 2 terminée : {0} écrits, {1} erreurs." -f ($toWrite.Count - $counts.Err), $counts.Err) -ForegroundColor DarkCyan
    }

    $log | Export-Csv -NoTypeInformation -Encoding UTF8 -Path $LogCsv

    Write-Host "`n===== Bilan réinjection AES =====" -ForegroundColor Cyan
    Write-Host ("  C_Reinject (éligibles)         : {0}" -f $counts.C) -ForegroundColor Green
    Write-Host ("  B_PasswordEvent (sans AES src) : {0}" -f $counts.B) -ForegroundColor Yellow
    Write-Host ("  SelfHealing (machines)         : {0}" -f $counts.Self)
    Write-Host ("  Exclus                         : {0}" -f $counts.Excl)
    Write-Host ("  Absents de la cible            : {0}" -f $counts.Absent)
    if ($counts.Err) { Write-Host ("  ERREURS d'écriture             : {0}" -f $counts.Err) -ForegroundColor Red }
    Write-Host ("  Journal : {0}" -f $LogCsv) -ForegroundColor DarkCyan
    if (-not $Execute) { Write-Host "`n  DRY-RUN : rien écrit. Relance avec -Execute (et -Limit 1000 pour un test de temps)." -ForegroundColor Yellow }

    [pscustomobject]$counts
}

Write-Host "Fonction chargée : Invoke-AesKeyReinjection v3 (pipeline). Dry-run par défaut ; -Execute [-Limit n]." -ForegroundColor Green
