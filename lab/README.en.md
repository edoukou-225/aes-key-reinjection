# Replay lab — reproduce the method end to end

*🇫🇷 Version française : [`README.md`](README.md)*

Build two **isolated** forests with **different names** (cross-realm test) and replay the whole chain, from the single-account proof to the full 2-DC cycle.

> ⚠️ **Isolated lab only.** Never in production or on a corporate network. These scripts promote domain controllers and handle secrets — use them only on throwaway VMs, on a private network.

> 🐢 **Slow VMs?** If everything crawls and "only moves when you wiggle the mouse", Hyper-V/VBS is depriving VirtualBox of hardware virtualization (Windows 11 default). **Reversible** fix in [`TROUBLESHOOTING.en.md`](TROUBLESHOOTING.en.md).

## Topology

- **1 VM** Windows Server → **source DC**, forest `OLD.LOCAL`.
- **1 VM** Windows Server → **target DC** (`DC1`), forest `NEW.LOCAL`.
- *(optional)* **1 more VM** → **2nd target DC** (`DC2`) for the full cycle (inter-site replication).
- The scripts name the VMs `OLDDC`, `NEWDC1`, `NEWDC2`; the documentation also says `DC1` / `DC2` for the two target DCs.
- **Private/isolated** network between the VMs; functional level **≥ 2008** (the scripts set 2016).
- **No trust relationship** is needed (*trustless* method): the source is read through **offline IFM**, or online with a source-domain `-Credential`.

> **What was tested.** Windows Server 2022 (build 20348.5870) on **Hyper-V**: scripts `01` to `04`, `99`, and `00-Create-HyperV-Lab.ps1` up to the installer starting. The **VirtualBox** script (`.bat`) has **not** been retested since its last change; if it fails, follow the manual setup.

## Run order

| # | Script | Where |
|---|---|---|
| 0 | `00-Create-HyperV-Lab.ps1 -ISO '<path>\WindowsServer.iso'` **or** `00-Create-VirtualBox-Lab.bat "<path>\WindowsServer.iso"` | Windows **host** (admin for Hyper-V) → creates the VMs. For the 3rd VM (step 3), Hyper-V: add `-VMs OLDDC,NEWDC1,NEWDC2 -RAM 2048MB`. If it fails: [manual VM setup](TROUBLESHOOTING.en.md#manual-vm-setup) |
| 0b | [Prepare each VM](#prepare-each-vm-step-0b) | **Inside each VM**, before any promotion: name, static IP, DSInternals, then **disconnect the Internet NIC** |
| 1 | `01-New-SourceForest.ps1` | Source VM → forest `OLD.LOCAL` (reboot) |
| 2 | `01-New-TargetForest.ps1` | Target VM → forest `NEW.LOCAL` (reboot) |
| 3 | `02-Add-SecondTargetDC.ps1` *(optional)* | 3rd VM joined to `NEW.LOCAL` → `DC2` (reboot) |
| 4 | `03-Populate-And-SimulateMigration.ps1 -Role Source` | Source DC |
| 5 | `03-Populate-And-SimulateMigration.ps1 -Role Target` | Target DC (creates the `RC4_ONLY` state) |
| 5b | `04-Build-Scenario.ps1 -Role Source` then `-Role Target` *(optional)* | Source DC then target DC: realistic scenario with populations **C** (recoverable), **B** (irreducible) and **P** (password changed after the migration: must **not** be reinjected) |
| 6 | Follow [`../docs/METHOD.en.md`](../docs/METHOD.en.md) §6 → §9 | IFM, dry-run, injection, AES logon proof, (optional) 2-DC cycle |
| 99 | `99-Remove-HyperV-Lab.ps1` then `-Execute` | **Host** (admin) → deletes the lab VMs, their disks (checkpoints included) and their folders. The parent image of a differencing disk is never deleted. **Dry-run by default.** `-IncludeSwitches` also removes the `adlab` switch. Step 0 then rebuilds a clean lab |

## Prepare each VM (step 0b)

In an administrator PowerShell inside each VM, **before** promoting it:

1. **Name**: `Rename-Computer OLDDC -Restart` (then `NEWDC1`, `NEWDC2`).
2. **DSInternals**, while the Internet NIC is connected: `Install-Module DSInternals`.
3. **Remove the Internet NIC** (on the Hyper-V host: `Get-VMNetworkAdapter -VMName OLDDC | Where-Object SwitchName -ne 'adlab' | Remove-VMNetworkAdapter`). The lab becomes truly isolated, and a DC with two NICs registers both addresses in DNS, which disturbs replication.
4. **Static IP** on the `adlab` NIC, mask 255.255.255.0, no gateway:

| VM | IP | DNS server |
|---|---|---|
| `OLDDC` | 10.0.0.10 | 10.0.0.10 |
| `NEWDC1` | 10.0.0.20 | 10.0.0.20 |
| `NEWDC2` | 10.0.0.30 | 10.0.0.20 |

5. `NEWDC2` only, once `NEWDC1` is promoted: `Add-Computer -DomainName NEW.LOCAL -Restart`, then log on with the **domain** administrator of `NEW`.
6. On the target DCs, once promoted, audit Kerberos success **and failure** (by GUID, so whatever the language) — otherwise a refusal leaves no trace:

```powershell
auditpol /set /subcategory:"{0CCE9242-69AE-11D9-BED3-505054503030}" /success:enable /failure:enable
```

> 🔑 **Lab account password.** No password is written in the scripts: `03`, `04` (and `New-LabUsers`) **prompt for it at launch** (masked input). Enter **the same one** on the source and target sides, otherwise the accounts are classified `MdpDifferent` and nothing is reinjected. On the target side, `04` also asks for the **new** password of population P. To automate: `-Password` and `-NewPassword` accept a `SecureString`.

At the end you have **anonymized evidence** (`Show-KeyState` captures `RC4_ONLY → AES_OK`, injection summary, event `4768` with `PreAuthEncryptionType` `0x12`, `replsummary`) **tied to no real environment** — enough to document and illustrate the method.
