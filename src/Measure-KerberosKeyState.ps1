<#
=====================================================================
 Measure-KerberosKeyState.ps1
=====================================================================
 Audit GÉNÉRIQUE (tout domaine, tout environnement) de l'état réel des
 clés Kerberos par compte : AES présent ou non, RC4 seul, sel.
 - Lecture en ligne (réplication / DCSync) OU hors ligne (copie IFM).
 - STREAME vers un CSV en comptant au passage : aucune sortie console en masse,
   tenable à 500 000 comptes.
 - Compare deux mesures (avant/après migration) : LOST_AES, SOURCE_NO_AES, SaltChanged.

 Dépendance : module DSInternals. PowerShell 5.1.
=====================================================================
#>
#Requires -Version 5.1

function ConvertTo-KeyRow {
    param($acc, [string] $Label)
    $kn = $null
    try { $kn = $acc.SupplementalCredentials.KerberosNew } catch { }
    $types = @(); $salt = $null
    if ($kn) {
        if ($kn.Credentials) { $types = @($kn.Credentials | ForEach-Object { "$($_.KeyType)" }) }
        $salt = $kn.DefaultSalt
        if (-not $salt -and ($kn.PSObject.Properties.Name -contains 'Salt')) { $salt = $kn.Salt }
    }
    $hasAes = [bool]@($types | Where-Object { $_ -match 'AES' }).Count
    $hasNt  = [bool]$acc.NTHash
    $status = if ($hasAes) { 'OK' } elseif ($hasNt) { 'RC4_ONLY' } else { 'NO_SECRET' }
    [pscustomobject]@{
        Label        = $Label
        Sam          = $acc.SamAccountName
        Enabled      = $acc.Enabled
        AES_Status   = $status
        HasNT_RC4    = $hasNt
        HasAES256    = [bool]@($types | Where-Object { $_ -match 'AES256' }).Count
        HasAES128    = [bool]@($types | Where-Object { $_ -match 'AES128' }).Count
        StoredEtypes = ($types -join ';')
        KerbSalt     = $salt
        PwdLastSet   = $acc.PasswordLastSet
    }
}

function Measure-KerberosKeyState {
    [CmdletBinding(DefaultParameterSetName='Replica')]
    param(
        [Parameter(Mandatory)] [string] $Label,
        [Parameter(ParameterSetName='Replica')] [string] $Server = $env:USERDNSDOMAIN,
        [Parameter(ParameterSetName='Replica')] [pscredential] $Credential,
        [Parameter(Mandatory,ParameterSetName='Offline')] [string] $DatabasePath,
        [Parameter(Mandatory,ParameterSetName='Offline')] $BootKeyHex,
        [string] $OutputCsv = ".\keystate-$Label-$(Get-Date -Format yyyyMMdd-HHmmss).csv",
        [switch] $PassThru          # renvoie les lignes seulement si demandé (sinon : pas de flood)
    )
    if (-not (Get-Module -ListAvailable -Name DSInternals)) { throw "Module DSInternals introuvable." }
    Import-Module DSInternals -ErrorAction Stop

    if ($PSCmdlet.ParameterSetName -eq 'Offline' -and -not (Test-Path -LiteralPath $DatabasePath)) {
        throw "Base introuvable : $DatabasePath  (vérifie le chemin / que l'IFM existe)."
    }

    $source = if ($PSCmdlet.ParameterSetName -eq 'Replica') {
        $p = @{ All = $true; Server = $Server }; if ($Credential) { $p.Credential = $Credential }
        Get-ADReplAccount @p
    } else {
        Get-ADDBAccount -All -DatabasePath $DatabasePath -BootKey $BootKeyHex
    }

    $tally = [ordered]@{ Total=0; OK=0; RC4_ONLY=0; NO_SECRET=0; RC4_ONLY_actifs=0 }

    Write-Host "[$Label] lecture en cours (streaming vers $OutputCsv)..." -ForegroundColor Cyan
    # Flux -> CSV, comptage au passage, AUCUN déversement console.
    $source | ForEach-Object {
        $r = ConvertTo-KeyRow -acc $_ -Label $Label
        $tally.Total++
        $tally[$r.AES_Status]++
        if ($r.AES_Status -eq 'RC4_ONLY' -and $r.Enabled) { $tally.RC4_ONLY_actifs++ }
        $r
    } | Export-Csv -NoTypeInformation -Encoding UTF8 -Path $OutputCsv

    Write-Host "`n=== [$Label] état des clés Kerberos ===" -ForegroundColor Cyan
    Write-Host ("  Total comptes : {0}" -f $tally.Total)
    Write-Host ("  AES OK        : {0}" -f $tally.OK)       -ForegroundColor Green
    Write-Host ("  RC4 seul      : {0}  (dont actifs : {1})" -f $tally.RC4_ONLY, $tally.RC4_ONLY_actifs) -ForegroundColor Yellow
    Write-Host ("  Sans secret   : {0}" -f $tally.NO_SECRET)
    Write-Host ("  CSV détaillé  : {0}" -f $OutputCsv) -ForegroundColor DarkCyan

    if ($PassThru) { Import-Csv $OutputCsv }
}

function Compare-KerberosKeyState {
    param(
        [Parameter(Mandatory)] [string] $BeforeCsv,    # SOURCE (avant)
        [Parameter(Mandatory)] [string] $AfterCsv,     # CIBLE (après)
        [string] $OutputCsv = ".\delta-$(Get-Date -Format yyyyMMdd-HHmmss).csv",
        [switch] $PassThru
    )
    foreach ($f in @($BeforeCsv, $AfterCsv)) { if (-not (Test-Path -LiteralPath $f)) { throw "CSV introuvable : $f" } }

    $idx = @{}
    Import-Csv $AfterCsv | ForEach-Object { $idx[$_.Sam] = $_ }
    $tally = [ordered]@{ OK=0; LOST_AES=0; SOURCE_NO_AES=0; ABSENT_TARGET=0; UNKNOWN=0 }

    Import-Csv $BeforeCsv | ForEach-Object {
        $b = $_; $a = if ($idx.ContainsKey($b.Sam)) { $idx[$b.Sam] } else { $null }
        $hadAes = ($b.HasAES256 -eq 'True') -or ($b.HasAES128 -eq 'True')
        $hasAes = $a -and ((($a.HasAES256 -eq 'True') -or ($a.HasAES128 -eq 'True')))
        $verdict = if (-not $a)                      { 'ABSENT_TARGET' }
                   elseif ($hadAes -and -not $hasAes){ 'LOST_AES' }
                   elseif ($hadAes -and $hasAes)     { 'OK' }
                   elseif (-not $hadAes)             { 'SOURCE_NO_AES' }
                   else                              { 'UNKNOWN' }
        $tally[$verdict]++
        [pscustomobject]@{
            Sam=$b.Sam; Verdict=$verdict
            Source_AES=$hadAes; Target_AES=[bool]$hasAes
            Source_Salt=$b.KerbSalt; Target_Salt=$(if($a){$a.KerbSalt}else{$null})
            SaltChanged=$(if($a -and $b.KerbSalt -and $a.KerbSalt){ $b.KerbSalt -ne $a.KerbSalt } else { $null })
        }
    } | Export-Csv -NoTypeInformation -Encoding UTF8 -Path $OutputCsv

    Write-Host "`n=== Comparaison SOURCE -> CIBLE ===" -ForegroundColor Cyan
    foreach ($k in $tally.Keys) { Write-Host ("  {0,-14}: {1}" -f $k, $tally[$k]) }
    Write-Host ("  Delta CSV : {0}" -f $OutputCsv) -ForegroundColor DarkCyan
    if ($PassThru) { Import-Csv $OutputCsv }
}

Write-Host "Fonctions chargées : Measure-KerberosKeyState, Compare-KerberosKeyState (CSV + synthèse, sans flood)" -ForegroundColor Green
