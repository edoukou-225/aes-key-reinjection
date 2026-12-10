<#
=====================================================================
 Invoke-UnitTests.ps1
=====================================================================
 Tests de la LOGIQUE (classement, journal, erreurs, lecture des événements), sans AD ni
 ntds.dit : le module DSInternals est remplacé par un faux module qui travaille en mémoire.
 Ils ne prouvent rien sur Kerberos ni sur l'écriture réelle : ça, c'est le labo (docs/PROOFS.md).

 Usage (poste Windows, PowerShell 5.1, sans droits particuliers) :
   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-UnitTests.ps1
 Code de sortie : nombre de tests en échec.
=====================================================================
#>
#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$script:failed = 0
function Assert([string] $Name, [bool] $Condition) {
    if ($Condition) { Write-Host "  [OK]    $Name" -ForegroundColor Green }
    else            { Write-Host "  [ECHEC] $Name" -ForegroundColor Red; $script:failed++ }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) "aesreinj-tests-$PID"
$mod = Join-Path $tmp 'DSInternals'
New-Item $mod -ItemType Directory -Force | Out-Null
'src', 'tgt' | ForEach-Object { Set-Content (Join-Path $tmp "$_.db") 'faux' }

# Faux module : $global:FakeDb[<nom de fichier>] = liste de comptes.
Set-Content (Join-Path $mod 'DSInternals.psm1') -Encoding UTF8 -Value @'
function Get-ADDBAccount { param([switch]$All, $DatabasePath, $BootKey) $global:FakeDb[(Split-Path $DatabasePath -Leaf)] }
function Set-ADDBAccountPasswordHash {
    [CmdletBinding()] param(
        [Parameter(ValueFromPipelineByPropertyName)]$SamAccountName, [Parameter(ValueFromPipelineByPropertyName)]$NTHash,
        [Parameter(ValueFromPipelineByPropertyName)]$SupplementalCredentials, $DatabasePath, $BootKey, [switch]$Force)
    begin { if ($global:FakeOpenError) { throw 'base en lecture seule' } }
    process {
        if ($SamAccountName -eq $global:FakeErrorOn) { throw 'objet introuvable' }
        $t = $global:FakeDb[(Split-Path $DatabasePath -Leaf)] | Where-Object SamAccountName -eq $SamAccountName
        $t.NTHash = $NTHash; $t.SupplementalCredentials = $SupplementalCredentials
    }
}
'@
function New-Account([string] $Sam, [int] $Rid, [byte] $Hash, [switch] $Aes, [string] $Type = 'User', $Sid) {
    $keys = @([pscustomobject]@{ KeyType = 'DES_CBC_MD5' })
    if ($Aes) { $keys += [pscustomobject]@{ KeyType = 'AES256_CTS_HMAC_SHA1_96' } }
    [pscustomobject]@{
        SamAccountName = $Sam; SamAccountType = $Type; NTHash = [byte[]](, $Hash * 16); PasswordLastSet = [datetime]'2020-01-02'
        Sid = $(if ($PSBoundParameters.ContainsKey('Sid')) { $Sid } else { [pscustomobject]@{ Value = "S-1-5-21-1-2-3-$Rid" } })
        SupplementalCredentials = [pscustomobject]@{ KerberosNew = [pscustomobject]@{ Credentials = $keys } }
    }
}
function Reset-Fake {
    $global:FakeOpenError = $false; $global:FakeErrorOn = $null
    $global:FakeDb = @{
        'src.db' = @(
            (New-Account 'Administrateur' 500 1 -Aes), (New-Account 'krbtgt' 502 2 -Aes)
            (New-Account 'c1' 1101 10 -Aes), (New-Account 'c2' 1102 11 -Aes), (New-Account 'c3' 1103 12 -Aes)
            (New-Account 'b1' 1104 20), (New-Account 'p1' 1105 30 -Aes), (New-Account 'p2' 1106 31 -Aes), (New-Account 'd1' 1107 40 -Aes)
            (New-Account 'absent' 1108 50 -Aes), (New-Account 'PC1$' 1109 60 -Aes -Type Computer)
            (New-Account 'sansSid' 0 70 -Aes -Sid $null), (New-Account 'renomme' 1110 80 -Aes))
        'tgt.db' = @(
            (New-Account 'Administrateur' 500 9), (New-Account 'krbtgt' 502 9)
            (New-Account 'C1' 2101 10), (New-Account 'c2' 2102 11), (New-Account 'c3' 2103 12)
            (New-Account 'b1' 2104 20), (New-Account 'p1' 2105 99 -Aes), (New-Account 'p2' 2106 98), (New-Account 'd1' 2107 40 -Aes)
            (New-Account 'PC1$' 2109 60 -Type Computer), (New-Account 'sansSid' 2110 70)
            (New-Account 'renomme' 500 80))      # compte intégré cible renommé
    }
}
function Invoke-Run([hashtable] $Extra = @{}) {
    $log = Join-Path $tmp 'log.csv'
    Remove-Item $log, (Join-Path $tmp 'log.errors.txt') -ErrorAction SilentlyContinue
    $p = @{ SourceDatabasePath = "$tmp\src.db"; SourceBootKey = 'x'; TargetDatabasePath = "$tmp\tgt.db"; TargetBootKey = 'x'; LogCsv = $log }
    $r = $null; $e = $null
    try { $r = Invoke-AesKeyReinjection @p @Extra 6>$null } catch { $e = $_ }
    $rows = @{}; if (Test-Path $log) { Import-Csv $log | ForEach-Object { $rows[$_.Sam] = $_ } }
    [pscustomobject]@{ Result = $r; Error = $e; Rows = $rows }
}
function Get-Target([string] $Sam) { $global:FakeDb['tgt.db'] | Where-Object SamAccountName -eq $Sam }

$oldPath = $env:PSModulePath
try {
    $env:PSModulePath = "$tmp;$oldPath"
    . "$PSScriptRoot\..\src\Invoke-AesKeyReinjection.ps1" 6>$null
    . "$PSScriptRoot\..\src\Test-KerberosAesCrossRealm.ps1" 6>$null

    Write-Host "Classement (dry-run)" -ForegroundColor Cyan
    Reset-Fake; $r = Invoke-Run
    Assert 'même mot de passe, AES source -> C_Reinject (nom insensible à la casse)' ($r.Rows['c1'].Scenario -eq 'C_Reinject' -and $r.Result.C -eq 3)
    Assert 'mot de passe changé, cible avec AES -> MdpDifferent' ($r.Rows['p1'].Scenario -eq 'MdpDifferent')
    Assert 'mot de passe changé, cible sans AES -> MdpDifferent, action distincte' ($r.Rows['p2'].Scenario -eq 'MdpDifferent' -and $r.Rows['p2'].Action -ne $r.Rows['p1'].Action)
    Assert 'cible déjà en AES, même mot de passe -> DejaAES' ($r.Rows['d1'].Scenario -eq 'DejaAES')
    $x = Invoke-Run @{ ExcludeSam = 'c1', 'c2'; Execute = $true }
    Assert '-ExcludeSam : comptes écartés et intacts, les autres écrits' ($x.Rows['c1'].Scenario -eq 'Exclu' -and $x.Rows['c2'].Scenario -eq 'Exclu' -and $x.Result.Ecrits -eq 1 -and @((Get-Target 'c1').SupplementalCredentials.KerberosNew.Credentials).Count -eq 1)
    Reset-Fake
    Assert 'pas d AES source -> B_PasswordEvent' ($r.Rows['b1'].Scenario -eq 'B_PasswordEvent')
    Assert 'RID < 1000 -> Exclu' ($r.Rows['krbtgt'].Scenario -eq 'Exclu' -and $r.Rows['Administrateur'].Scenario -eq 'Exclu')
    Assert 'SID illisible -> Exclu' ($r.Rows['sansSid'].Scenario -eq 'Exclu')
    Assert 'compte intégré côté cible -> Exclu' ($r.Rows['renomme'].Scenario -eq 'Exclu')
    Assert 'machine -> SelfHealing ; absent -> AbsentCible' ($r.Rows['PC1$'].Scenario -eq 'SelfHealing' -and $r.Rows['absent'].Scenario -eq 'AbsentCible')
    Assert 'dry-run : rien écrit' ($r.Result.Ecrits -eq 0 -and -not (Get-Target 'c1').SupplementalCredentials.KerberosNew.Credentials[1])
    Assert 'journal : colonnes attendues, aucun secret' (($r.Rows['c1'].PSObject.Properties.Name -join ',') -eq 'Sam,Scenario,Action,SourceHasAES,CiblePwdLastSet')

    Write-Host "Écriture" -ForegroundColor Cyan
    Reset-Fake; $r = Invoke-Run @{ Execute = $true }
    Assert 'les 3 comptes C sont écrits' ($r.Result.Ecrits -eq 3 -and $r.Rows['c3'].Action -eq 'réinjecté')
    Assert 'le mot de passe changé après migration est intact' ((Get-Target 'p1').NTHash[0] -eq 99 -and (Get-Target 'p2').NTHash[0] -eq 98)
    $r = Invoke-Run
    Assert 'relance : les comptes écrits passent en DejaAES' ($r.Result.C -eq 0 -and $r.Result.DejaAES -eq 4)
    Reset-Fake; $r = Invoke-Run @{ Execute = $true; BatchSize = 2 }
    Assert '-BatchSize : mêmes écritures' ($r.Result.Ecrits -eq 3 -and $r.Rows['c1'].Action -eq 'réinjecté' -and $r.Rows['c3'].Action -eq 'réinjecté')

    Write-Host "-Limit" -ForegroundColor Cyan
    Reset-Fake; $r = Invoke-Run @{ Execute = $true; Limit = 1 }
    Assert 'un seul compte écrit' ($r.Result.Ecrits -eq 1 -and $r.Result.C -eq 3)
    Assert 'le journal distingue écrit / non écrit' ($r.Rows['c1'].Action -eq 'réinjecté' -and $r.Rows['c2'].Action -like 'non écrit*' -and $r.Rows['c3'].Action -like 'non écrit*')

    Write-Host "Erreurs" -ForegroundColor Cyan
    Reset-Fake; $global:FakeErrorOn = 'c2'; $r = Invoke-Run @{ Execute = $true }
    Assert 'erreur sur un compte : la fonction échoue' ($null -ne $r.Error)
    Assert 'journal exact : c1 écrit, c2 en erreur, c3 non écrit' ($r.Rows['c1'].Action -eq 'réinjecté' -and $r.Rows['c2'].Action -like 'ERREUR*' -and $r.Rows['c3'].Action -like 'non écrit*')
    Assert 'fichier d erreurs créé' (Test-Path (Join-Path $tmp 'log.errors.txt'))
    Reset-Fake; $global:FakeOpenError = $true; $r = Invoke-Run @{ Execute = $true }
    Assert 'base cible impossible à ouvrir : aucun compte annoncé écrit' ($null -ne $r.Error -and -not ($r.Rows.Values | Where-Object Action -eq 'réinjecté'))
    Reset-Fake; $r = Invoke-Run @{ TargetDatabasePath = "$tmp\src.db" } 2>$null
    Assert 'source = cible : refus' ($null -ne $r.Error)

    Write-Host "Lecture des événements Kerberos" -ForegroundColor Cyan
    function New-Event([int] $Id, [string] $Sam, [string] $Status, [string] $Pre, [int] $Sec) {
        $preXml = if ($Pre) { "<Data Name='PreAuthEncryptionType'>$Pre</Data>" }
        $xml = "<Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'><System><EventID>$Id</EventID><TimeCreated SystemTime='$((Get-Date).ToUniversalTime().AddSeconds($Sec).ToString('o'))'/></System><EventData><Data Name='TargetUserName'>$Sam</Data><Data Name='Status'>$Status</Data><Data Name='TicketEncryptionType'>0x12</Data>$preXml<Data Name='CertIssuerName'></Data><Data Name='CertThumbprint'/><Data Name='IpAddress'>::1</Data></EventData></Event>"
        $o = [pscustomobject]@{ Xml = $xml }; $o | Add-Member ScriptMethod ToXml { $this.Xml } -PassThru
    }
    function Get-WinEvent { param($ComputerName, $FilterHashtable, $ErrorAction) $script:events }   # masque la vraie commande
    function Get-Verdict { (Get-KerberosLogonVerdict -Sam 'u1' 6>$null).Verdict }
    $script:events = @(New-Event 4768 'u1' '0x0' '0x12' 0);  Assert 'pré-auth AES256 -> AES_PROUVE' ((Get-Verdict) -eq 'AES_PROUVE')
    $script:events = @(New-Event 4768 'u1' '0x0' '0x17' 0);  Assert 'pré-auth RC4, ticket 0x12 -> PAS_AES' ((Get-Verdict) -eq 'PAS_AES')
    $script:events = @(New-Event 4768 'u1' '0x0' '' 0);      Assert 'pas de champ pré-auth -> NON_CONCLUANT' ((Get-Verdict) -eq 'NON_CONCLUANT')
    $script:events = @(New-Event 4768 'u1' '0xE' '' 0);      Assert '4768 en échec -> ECHEC (pas un succès)' ((Get-Verdict) -eq 'ECHEC')
    $script:events = @((New-Event 4768 'u1' '0x0' '0x12' -60), (New-Event 4771 'u1' '0x18' '' 0))
    Assert 'succès puis échec : le dernier essai compte' ((Get-Verdict) -eq 'ECHEC')
    $script:events = @(New-Event 4768 'u10' '0x0' '0x12' 0); Assert 'u10 n est pas confondu avec u1' ((Get-Verdict) -eq 'AUCUN')
}
finally {
    $env:PSModulePath = $oldPath
    Remove-Module DSInternals -ErrorAction SilentlyContinue
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Variable FakeDb, FakeErrorOn, FakeOpenError -Scope Global -ErrorAction SilentlyContinue
}
Write-Host ("`n{0}" -f $(if ($script:failed) { "$($script:failed) test(s) en échec." } else { 'Tous les tests passent.' })) -ForegroundColor $(if ($script:failed) { 'Red' } else { 'Green' })
exit $script:failed
