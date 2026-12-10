# Lab troubleshooting

*🇫🇷 Version française : [`TROUBLESHOOTING.md`](TROUBLESHOOTING.md)*

- [Manual VM setup](#manual-vm-setup) — if `00-Create-*` fails on your hypervisor version.
- [Slow VirtualBox lab](#slow-virtualbox-lab) — VBS / Hyper-V active on the host.

---

## Manual VM setup

Fallback reference if the `00-Create-*` scripts get stuck. Same settings as the scripts: 2 VMs `OLDDC` and `NEWDC1` (+ optional `NEWDC2`), 2560 MB RAM, 2 vCPUs, 40 GB disk, one adapter on the **isolated internal network `adlab`**, one adapter with Internet access.

### Hyper-V (Hyper-V Manager, as administrator)
1. **Switch**: *Virtual Switch Manager* → **Internal** → name `adlab`.
2. **New VM**: **Generation 2**, 2560 MB memory (**uncheck dynamic memory**: not recommended for a domain controller), network `adlab`, new 40 GB disk.
3. At the *Installation Options* step: **Install an operating system from a bootable image file** → select the **`.iso` file** (not the folder).
4. **VM settings**:
   - *Processor*: 2.
   - *Security*: keep **Enable Secure Boot**, "Microsoft Windows" template (the Windows Server ISO is signed).
   - *Firmware*: move the **DVD Drive** to the **top** of the boot order.
   - *Add Hardware* → **Network Adapter** → `Default Switch` (Internet).
5. Start it, then **press a key immediately** at "Press any key to boot from CD or DVD" (otherwise: *Action → Reset*).

PowerShell equivalent for a VM already created without the ISO:
```powershell
Add-VMDvdDrive -VMName OLDDC -Path '<path>\WindowsServer.iso'
Set-VMFirmware -VMName OLDDC -FirstBootDevice (Get-VMDvdDrive -VMName OLDDC)
```

### VirtualBox
1. **New**: name `OLDDC`, ISO image = the **`.iso` file**, type *Windows Server 2022 (64-bit)*. Check **Skip Unattended Installation**.
2. 2560 MB memory, **2 processors**, 40 GB disk.
3. **Settings**:
   - *System*: **Optical** first in the boot order; **I/O APIC** enabled (required with 2 CPUs).
   - *Network*: Adapter 1 = **Internal Network** `adlab`; Adapter 2 = **NAT**.
   - *Storage*: check that the ISO is on the optical drive.
4. Repeat for `NEWDC1` (and `NEWDC2`).

---

## Slow VirtualBox lab

### Symptom
VMs are **extremely slow**; "it only moves when you move the mouse". Reproduced identically on several hosts.

### Cause
VirtualBox does **not get native hardware virtualization** (VT-x/AMD-V) because a **Windows hypervisor is active** on the host: **Hyper-V** and/or **VBS** (*Virtualization-Based Security*, including "Memory integrity" / *Core Isolation*). Enabled **by default on Windows 11**. VirtualBox then falls back to a slow mode.

### Confirm (read-only)
**Admin** command prompt on the host:
```
systeminfo | findstr /C:"Hyper-V"
```
"**A hypervisor has been detected**" = cause confirmed. Another hint: a **turtle/snail** icon at the bottom of the VM window (instead of a "V").

### Fix — Option A (safest, recommended): dedicated boot entry
Changes **nothing** about your usual boot. **Admin** prompt:
```
bcdedit /copy {current} /d "Windows (Lab without Hyper-V)"
bcdedit /set {GUID_shown} hypervisorlaunchtype off
```
On next boot, pick **"Windows (Lab without Hyper-V)"** for the lab. With no hypervisor launched, VBS/HVCI is not active for that session → VirtualBox gets VT-x back. Your normal entry stays intact.
**Roll back:** `bcdedit /delete {GUID}` (removes only the lab entry).

### Fix — Option B (global, if you prefer): disable the hypervisor
```
bcdedit /set hypervisorlaunchtype off
```
+ turn off "**Memory integrity**": Windows Security → Device security → Core isolation. **Reboot.**
**Roll back:** `bcdedit /set hypervisorlaunchtype auto` + turn memory integrity back on.

### VM settings that help (VM powered off)
```
VBoxManage modifyvm "OLDDC"  --ioapic on
VBoxManage modifyvm "NEWDC1" --ioapic on
```
+ **Guest Additions** (smooth mouse/display) + **High performance** power plan (`powercfg /setactive SCHEME_MIN`).

### Trade-offs to know
While the hypervisor is disabled (Option B, or while you are in the "Lab" entry of Option A): **Hyper-V, WSL2, Docker Desktop (WSL2 backend), Windows Sandbox and "Memory integrity" are inactive**. This is intended (it is what gives VT-x back to VirtualBox), **temporary and reversible**. If you use Docker/WSL2 daily, **Option A** is ideal: your normal boot keeps everything.

### Still slow afterwards (cause other than Hyper-V)
- **Server Core** (no GUI) for the VMs → much lighter; the evidence is PowerShell output, perfect as console captures.
- A small **cloud VM** (Windows Server evaluation) for the duration of the replay.
- Check that **VT-x/AMD-V is enabled in the host BIOS/UEFI**.
