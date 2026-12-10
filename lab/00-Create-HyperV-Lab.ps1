<#
  Phase 0 (ALTERNATIVE Hyper-V) — cote HOTE Windows, en ADMINISTRATEUR.
  Cree le reseau interne isole + un reseau externe (Internet) et les VMs.
  A preferer a VirtualBox quand VBS / Integrite de la memoire est actif :
  Hyper-V cohabite avec VBS (pas de desactivation), vitesse native.

  Le travail DANS les VMs (scripts 01->03, docs\METHOD.md) est identique.

  ⚠️ Laboratoire isole uniquement. Jamais en production ni sur un reseau d'entreprise.
#>
#Requires -RunAsAdministrator
#Requires -Version 5.1
# Usage :
#   .\00-Create-HyperV-Lab.ps1 -ISO 'D:\chemin\vers\WindowsServer2022.iso'
#   Cycle complet (3 VMs) :
#   .\00-Create-HyperV-Lab.ps1 -ISO 'D:\chemin\vers\WindowsServer2022.iso' -VMs OLDDC,NEWDC1,NEWDC2 -RAM 2048MB
param(
    # Chemin COMPLET du FICHIER .iso (pas du dossier qui le contient).
    [string] $ISO = 'C:\ISO\WindowsServer2022_Eval.iso',
    # Noms des VMs a creer. Ajoute NEWDC2 pour le cycle complet (2 DC cibles).
    [ValidateNotNullOrEmpty()]
    [string[]] $VMs = @('OLDDC','NEWDC1'),
    # RAM de demarrage par VM. Avec 3 VMs, baisse a 2048MB si l'hote est juste en memoire.
    [ValidateRange(1GB, 64GB)]
    [long] $RAM = 2560MB
)
$ErrorActionPreference = 'Stop'

# ---------------------- A ADAPTER ----------------------
$VMDir = 'C:\HyperV'
$IntSw = 'adlab'                    # reseau INTERNE isole (AD / DNS / replication)
$ExtSw = 'ext'                     # acces Internet (installer DSInternals, recuperer le depot)
$Disk  = 40GB
# -------------------------------------------------------

# Verif prealable : l'ISO DOIT exister, sinon la VM demarre dans le vide (boot PXE).
if (-not (Test-Path -LiteralPath $ISO -PathType Leaf)) {
    throw "ISO introuvable : '$ISO'. Passe le chemin COMPLET du fichier .iso (pas le dossier) : .\00-Create-HyperV-Lab.ps1 -ISO 'C:\Users\toi\Documents\ISO\WS_2022.iso'"
}
$ISO = (Resolve-Path -LiteralPath $ISO).Path

# 0) Hyper-V present ?
if ((Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All).State -ne 'Enabled') {
    Write-Warning "Hyper-V n'est pas active. Lance :`n  Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All -All`npuis REDEMARRE et relance ce script."
    return
}

# 1) Commutateur INTERNE isole (VMs + hote, PAS d'Internet)
if (-not (Get-VMSwitch -Name $IntSw -ErrorAction SilentlyContinue)) {
    New-VMSwitch -Name $IntSw -SwitchType Internal | Out-Null
    Write-Host "Switch interne '$IntSw' cree." -ForegroundColor Green
}

# 2) Acces Internet. On prefere le "Default Switch" (NAT fourni par Windows 10/11) :
#    aucun rebind de la carte de l'hote, fonctionne aussi en Wi-Fi.
#    A defaut, commutateur EXTERNE (rebind BREF de la carte reseau de l'hote).
if (Get-VMSwitch -Name 'Default Switch' -ErrorAction SilentlyContinue) {
    $ExtSw = 'Default Switch'
    Write-Host "Acces Internet via '$ExtSw' (NAT Windows)." -ForegroundColor Green
} elseif (-not (Get-VMSwitch -Name $ExtSw -ErrorAction SilentlyContinue)) {
    $nic = Get-NetAdapter -Physical | Where-Object Status -eq 'Up' | Select-Object -First 1
    if ($nic) {
        try {
            New-VMSwitch -Name $ExtSw -NetAdapterName $nic.Name -AllowManagementOS $true | Out-Null
            Write-Host "Switch externe '$ExtSw' cree sur '$($nic.Name)'." -ForegroundColor Green
        } catch {
            Write-Warning "Switch externe impossible sur '$($nic.Name)' (non bloquant) : $($_.Exception.Message)"
        }
    } else {
        Write-Warning "Aucune carte physique UP trouvee : pas de switch externe. Tu transfereras les fichiers avec Copy-VMFile (Guest Service Interface active plus bas)."
    }
}

# 3) Les VMs (Generation 2 / UEFI, demarrage securise actif : l'ISO Windows Server est signe)
New-Item $VMDir -ItemType Directory -Force | Out-Null
foreach ($vm in $VMs) {
    if (Get-VM -Name $vm -ErrorAction SilentlyContinue) {
        Write-Warning "VM $vm deja presente : ignoree (supprime-la avec Remove-VM pour la recreer)."
        continue
    }
    $vhd = Join-Path $VMDir "$vm.vhdx"
    New-VM -Name $vm -MemoryStartupBytes $RAM -Generation 2 -NewVHDPath $vhd -NewVHDSizeBytes $Disk -SwitchName $IntSw -Path $VMDir | Out-Null
    Set-VM -Name $vm -ProcessorCount 2 -AutomaticCheckpointsEnabled $false -CheckpointType Standard -StaticMemory   # pas de memoire dynamique sur un DC
    if (Get-VMSwitch -Name $ExtSw -ErrorAction SilentlyContinue) {
        Add-VMNetworkAdapter -VMName $vm -SwitchName $ExtSw        # 2e carte = Internet
    }
    # Une VM Generation 2 n'a PAS de lecteur DVD par defaut : Set-VMDvdDrive seul ne fait rien
    # (sans erreur) -> VM sans ISO. On AJOUTE donc le lecteur avec l'ISO monte, puis on demarre dessus.
    $dvd = Get-VMDvdDrive -VMName $vm
    if ($dvd) { Set-VMDvdDrive -VMName $vm -Path $ISO }
    else      { Add-VMDvdDrive -VMName $vm -Path $ISO }
    $dvd = Get-VMDvdDrive -VMName $vm | Select-Object -First 1
    if (-not $dvd -or $dvd.Path -ne $ISO) { throw "ISO non montee sur $vm." }
    Set-VMFirmware -VMName $vm -EnableSecureBoot On -SecureBootTemplate MicrosoftWindows -FirstBootDevice $dvd
    # Active "Guest Service Interface" (Copy-VMFile) par GUID -> independant de la langue de Windows. Non bloquant.
    try { Get-VMIntegrationService -VMName $vm | Where-Object Id -like '*6C09BB55-D683-4DA0-8931-C9BF705F6480*' | Enable-VMIntegrationService }
    catch { Write-Warning "Guest Service Interface non active (non bloquant) : $($_.Exception.Message)" }
    Write-Host "VM $vm creee (NIC1=$IntSw, NIC2=$ExtSw)." -ForegroundColor Green
}

Write-Host "`nDemarrer :  vmconnect localhost OLDDC  puis cliquer 'Demarrer'   (idem NEWDC1)" -ForegroundColor Cyan
Write-Host "  /!\ Au demarrage, 'Press any key to boot from CD or DVD' : appuie VITE sur une touche," -ForegroundColor Yellow
Write-Host "      sinon la VM passe au reseau (PXE). Dans ce cas : Action > Reinitialiser, et rappuie." -ForegroundColor Yellow
Write-Host "Installe Windows Server (Desktop Experience), puis suis lab\README.md (IP fixes, DSInternals, scripts 01 -> 04)." -ForegroundColor Cyan
Write-Host "Transfert du depot sans Internet, au besoin :" -ForegroundColor DarkCyan
Write-Host "  Copy-VMFile OLDDC -SourcePath <chemin>\aes-key-reinjection.zip -DestinationPath C:\lab\ -CreateFullPath -FileSource Host" -ForegroundColor DarkGray
