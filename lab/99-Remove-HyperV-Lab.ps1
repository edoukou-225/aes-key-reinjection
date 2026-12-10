<#
  Nettoyage du labo Hyper-V -- cote HOTE Windows, en ADMINISTRATEUR.
  Supprime les VMs du labo, leurs disques (y compris les .avhdx de checkpoints)
  et leurs dossiers, pour pouvoir relancer 00-Create-HyperV-Lab.ps1 sur une base propre.

  DRY-RUN PAR DEFAUT : sans -Execute, le script affiche ce qu'il supprimerait et ne touche a rien.
  Seules les VMs NOMMEES dans -VMs sont concernees ; aucune autre VM de l'hote n'est touchee.

  /!\ Laboratoire isole uniquement. Suppression DEFINITIVE (pas de corbeille).
#>
#Requires -RunAsAdministrator
#Requires -Version 5.1
# Usage :
#   .\99-Remove-HyperV-Lab.ps1                    # dry-run : liste ce qui serait supprime
#   .\99-Remove-HyperV-Lab.ps1 -Execute           # supprime reellement
#   .\99-Remove-HyperV-Lab.ps1 -Execute -IncludeSwitches   # + le switch interne 'adlab'
param(
    # VMs a supprimer (memes noms que 00-Create-HyperV-Lab.ps1). Les absentes sont ignorees.
    [ValidateNotNullOrEmpty()]
    [string[]] $VMs = @('OLDDC','NEWDC1','NEWDC2'),
    # Dossier des VMs (celui de 00-Create-HyperV-Lab.ps1).
    [string] $VMDir = 'C:\HyperV',
    # Supprime aussi le switch INTERNE du labo. Le 'Default Switch' de Windows n'est jamais touche.
    [switch] $IncludeSwitches,
    # Sans ce switch : dry-run (rien n'est supprime).
    [switch] $Execute
)
$ErrorActionPreference = 'Stop'
$IntSw = 'adlab'

# Disque + chaine de ses checkpoints : .avhdx -> ... -> .vhdx de la VM, et on S'ARRETE la.
# Si ce .vhdx est lui-meme un disque de differenciation, son parent est une image de base,
# peut-etre partagee avec d'autres VMs : elle n'est jamais supprimee.
function Get-VhdChain {
    param([string] $Path)
    while ($Path) {
        $Path
        if ($Path -notmatch '\.avhdx?$') { break }
        try { $Path = (Get-VHD -Path $Path).ParentPath } catch { $Path = $null }
    }
}

$mode = if ($Execute) { 'EXECUTION' } else { 'DRY-RUN (rien ne sera supprime ; ajoute -Execute)' }
Write-Host "Mode : $mode" -ForegroundColor $(if ($Execute) { 'Yellow' } else { 'Cyan' })

$found = 0
foreach ($name in $VMs) {
    $vm = Get-VM -Name $name -ErrorAction SilentlyContinue
    if (-not $vm) { Write-Host "  $name : absente, ignoree." -ForegroundColor DarkGray; continue }
    $found++

    # Inventaire AVANT suppression (Remove-VM ne supprime pas les disques).
    $disks = @(Get-VMHardDiskDrive -VMName $name | Where-Object Path |
               ForEach-Object { Get-VhdChain $_.Path } | Sort-Object -Unique)
    $dirs  = @($vm.Path, (Join-Path $VMDir $name)) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Sort-Object -Unique

    Write-Host "  $name ($($vm.State), $(@(Get-VMSnapshot -VMName $name).Count) checkpoint(s))" -ForegroundColor White
    $disks | ForEach-Object { Write-Host "    disque  : $_" }
    $disks | Where-Object { $_ -notmatch '\.avhdx?$' } | ForEach-Object {
        $parent = $null; try { $parent = (Get-VHD -Path $_).ParentPath } catch { }
        if ($parent) { Write-Host "    image de base CONSERVEE : $parent" -ForegroundColor DarkGray }
    }
    $dirs  | ForEach-Object { Write-Host "    dossier : $_" }
    if (-not $Execute) { continue }

    if ($vm.State -ne 'Off') { Stop-VM -Name $name -TurnOff -Force }
    Remove-VM -Name $name -Force
    foreach ($d in $disks) { if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Force } }
    # Dossier supprime seulement s'il est vide apres Remove-VM (on n'efface pas un dossier partage).
    foreach ($d in $dirs) {
        if ((Test-Path -LiteralPath $d) -and -not (Get-ChildItem -LiteralPath $d -Recurse -Force -File)) {
            Remove-Item -LiteralPath $d -Recurse -Force
        } elseif (Test-Path -LiteralPath $d) {
            Write-Warning "Dossier non vide conserve (verifie son contenu) : $d"
        }
    }
    Write-Host "    -> supprimee." -ForegroundColor Green
}

if ($IncludeSwitches) {
    if (Get-VMSwitch -Name $IntSw -ErrorAction SilentlyContinue) {
        Write-Host "  switch  : $IntSw"
        if ($Execute) { Remove-VMSwitch -Name $IntSw -Force; Write-Host "    -> supprime." -ForegroundColor Green }
    } else {
        Write-Host "  switch $IntSw : absent." -ForegroundColor DarkGray
    }
}

if ($found -eq 0) { Write-Host "Aucune VM du labo trouvee." -ForegroundColor DarkGray }
elseif (-not $Execute) { Write-Host "`nDry-run termine. Relance avec -Execute pour supprimer." -ForegroundColor Cyan }
else { Write-Host "`nLabo supprime. Pour en recreer un : .\00-Create-HyperV-Lab.ps1 -ISO '<chemin>\WS.iso'" -ForegroundColor Cyan }
