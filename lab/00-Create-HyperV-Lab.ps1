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
$ErrorActionPreference = 'Stop'

# ---------------------- A ADAPTER ----------------------
$ISO   = 'C:\ISO\WindowsServer2022_Eval.iso'
$VMDir = 'C:\HyperV'
$IntSw = 'adlab'                    # reseau INTERNE isole (AD / DNS / replication)
$ExtSw = 'ext'                     # acces Internet (installer DSInternals, recuperer le depot)
$RAM   = 2560MB
$Disk  = 40GB
$VMs   = 'OLDDC','NEWDC1'           # ajoute ,'NEWDC2' pour le cycle complet (baisse alors $RAM a 2048MB)
# -------------------------------------------------------

# Verif prealable : l'ISO DOIT exister, sinon la VM demarre dans le vide (boot PXE).
if (-not (Test-Path $ISO)) {
    throw "ISO introuvable : '$ISO'. Edite la variable `$ISO en haut du script avec le vrai chemin de ton ISO Windows Server (ex. C:\Users\toi\Documents\ISO\WS_2022.iso)."
}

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

# 2) Commutateur EXTERNE (Internet) — rebind BREF de la carte reseau de l'hote
if (-not (Get-VMSwitch -Name $ExtSw -ErrorAction SilentlyContinue)) {
    $nic = Get-NetAdapter -Physical | Where-Object Status -eq 'Up' | Select-Object -First 1
    if ($nic) {
        New-VMSwitch -Name $ExtSw -NetAdapterName $nic.Name -AllowManagementOS $true | Out-Null
        Write-Host "Switch externe '$ExtSw' cree sur '$($nic.Name)'." -ForegroundColor Green
    } else {
        Write-Warning "Aucune carte physique UP trouvee : pas de switch externe. Tu transfereras les fichiers avec Copy-VMFile (Guest Service Interface active plus bas)."
    }
}

# 3) Les VMs (Generation 2 / UEFI, Secure Boot OFF pour un eval sans tracas)
New-Item $VMDir -ItemType Directory -Force | Out-Null
foreach ($vm in $VMs) {
    $vhd = Join-Path $VMDir "$vm.vhdx"
    New-VM -Name $vm -MemoryStartupBytes $RAM -Generation 2 -NewVHDPath $vhd -NewVHDSizeBytes $Disk -SwitchName $IntSw -Path $VMDir | Out-Null
    Set-VM -Name $vm -ProcessorCount 2 -AutomaticCheckpointsEnabled $false -CheckpointType Standard
    if (Get-VMSwitch -Name $ExtSw -ErrorAction SilentlyContinue) {
        Add-VMNetworkAdapter -VMName $vm -SwitchName $ExtSw        # 2e carte = Internet
    }
    Set-VMDvdDrive -VMName $vm -Path $ISO
    Set-VMFirmware -VMName $vm -EnableSecureBoot Off -FirstBootDevice (Get-VMDvdDrive -VMName $vm)
    # Active "Guest Service Interface" (Copy-VMFile) par GUID -> independant de la langue de Windows. Non bloquant.
    try { Get-VMIntegrationService -VMName $vm | Where-Object Id -like '*6C09BB55-D683-4DA0-8931-C9BF705F6480*' | Enable-VMIntegrationService }
    catch { Write-Warning "Guest Service Interface non active (non bloquant) : $($_.Exception.Message)" }
    Write-Host "VM $vm creee (NIC1=$IntSw, NIC2=$ExtSw)." -ForegroundColor Green
}

Write-Host "`nDemarrer :  Start-VM OLDDC ; vmconnect localhost OLDDC   (idem NEWDC1)" -ForegroundColor Cyan
Write-Host "Installe Windows Server (Desktop Experience), puis suis lab\README.md : scripts 01 -> 03." -ForegroundColor Cyan
Write-Host "Transfert du depot sans Internet, au besoin :" -ForegroundColor DarkCyan
Write-Host "  Copy-VMFile OLDDC -SourcePath C:\vbox-share\aes-key-reinjection.zip -DestinationPath C:\lab\ -CreateFullPath -FileSource Host" -ForegroundColor DarkGray
