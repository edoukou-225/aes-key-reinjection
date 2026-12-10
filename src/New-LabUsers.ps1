<#
=====================================================================
 New-LabUsers.ps1  —  génère en masse des comptes de test dans un domaine.
=====================================================================
 But : peupler un domaine de labo pour éprouver la réinjection AES et la
 réintroduction à l'échelle. Les comptes reçoivent un mot de passe => des
 clés AES sont générées (DFL >= 2008), comme en vrai.

 À lancer dans CHAQUE domaine du test (même préfixe + même nombre => mêmes
 SamAccountName des deux côtés, donc appariés par l'injecteur).

 Nettoyage : Remove-ADOrganizationalUnit "OU=<OUName>,<domaine>" -Recursive -Confirm:$false
=====================================================================
#>
#Requires -Version 5.1

function New-LabUsers {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [int] $Count,
        [string] $Prefix   = 'u',
        [string] $OUName   = 'LabUsers',
        # Mot de passe commun des comptes de labo. Jamais en dur : demandé (masqué) s'il est omis.
        [SecureString] $Password,
        [string] $Server   = $env:USERDNSDOMAIN,
        [int]    $StartAt  = 1          # pour répartir la création sur plusieurs consoles en parallèle
    )
    Import-Module ActiveDirectory -ErrorAction Stop

    $dn  = (Get-ADDomain -Server $Server).DistinguishedName
    $ou  = "OU=$OUName,$dn"
    if (-not (Get-ADOrganizationalUnit -Filter "Name -eq '$OUName'" -Server $Server -ErrorAction SilentlyContinue)) {
        New-ADOrganizationalUnit -Name $OUName -Path $dn -ProtectedFromAccidentalDeletion:$false -Server $Server
        Write-Host "OU créée : $ou" -ForegroundColor DarkCyan
    }

    if (-not $Password -or $Password.Length -eq 0) {
        $Password = Read-Host -AsSecureString 'Mot de passe des comptes de labo (le MEME dans la source et la cible)'
    }
    if ($Password.Length -eq 0) { throw 'Mot de passe vide : relance et saisis un mot de passe conforme à la politique du domaine.' }
    $sec = $Password
    $end = $StartAt + $Count - 1
    $sw  = [System.Diagnostics.Stopwatch]::StartNew()
    $done = 0; $err = 0; $exist = 0

    for ($i = $StartAt; $i -le $end; $i++) {
        $sam = '{0}{1:D7}' -f $Prefix, $i
        try {
            New-ADUser -Name $sam -SamAccountName $sam -AccountPassword $sec -Enabled $true `
                       -PasswordNeverExpires $true -Path $ou -Server $Server -ErrorAction Stop
            $done++
        } catch {
            # Type d'exception plutôt que texte du message : indépendant de la langue de Windows.
            if ($_.Exception -is [Microsoft.ActiveDirectory.Management.ADIdentityAlreadyExistsException]) { $exist++ }
            else { $err++; if ($err -le 5) { Write-Warning "$sam : $($_.Exception.Message)" } }
        }
        if ($i % 1000 -eq 0) {
            $rate = $done / [math]::Max($sw.Elapsed.TotalSeconds,0.001)
            Write-Host ("  {0,8} / {1} créés  (~{2:n0}/s)" -f $done, $Count, $rate) -ForegroundColor DarkGray
        }
    }
    $sw.Stop()
    $rate = $done / [math]::Max($sw.Elapsed.TotalSeconds,0.001)
    Write-Host ("Terminé : {0} comptes, {1} erreurs, en {2} (~{3:n0}/s)." -f $done, $err, $sw.Elapsed, $rate) -ForegroundColor Green
    if ($exist) { Write-Warning "$exist compte(s) existaient déjà : laissés tels quels, leur mot de passe n'a PAS été changé." }
    if ($done)  { Write-Host ("Débit observé => estimation pour 500 000 : ~{0:n1} h" -f (500000/$rate/3600)) -ForegroundColor Yellow }
}

Write-Host "Fonction chargée : New-LabUsers -Count <n> [-Prefix u] [-OUName LabUsers] [-Server <domaine>] [-Password <SecureString>]" -ForegroundColor Green
