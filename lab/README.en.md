# Replay lab — reproduce the method end to end

*🇫🇷 Version française : [`README.md`](README.md)*

Build two **isolated** forests with **different names** (cross-realm test) and replay the whole chain, from the single-account proof to the full 2-DC cycle.

> ⚠️ **Isolated lab only.** Never in production or on a corporate network. These scripts promote domain controllers and handle secrets — use them only on throwaway VMs, on a private network.

> 🐢 **Slow VMs?** If everything crawls and "only moves when you wiggle the mouse", Hyper-V/VBS is depriving VirtualBox of hardware virtualization (Windows 11 default). **Reversible** fix in [`TROUBLESHOOTING.en.md`](TROUBLESHOOTING.en.md).

## Topology

- **1 VM** Windows Server → **source DC**, forest `OLD.LOCAL`.
- **1 VM** Windows Server → **target DC** (`DC1`), forest `NEW.LOCAL`.
- *(optional)* **1 more VM** → **2nd target DC** (`DC2`) for the full cycle (inter-site replication).
- **Private/isolated** network between the VMs; functional level **≥ 2008** (the scripts set 2016).
- **No trust relationship** is needed (*trustless* method): the source is read through **offline IFM**, or online with a source-domain `-Credential`.

## Run order

| # | Script | Where |
|---|---|---|
| 0 | `00-Create-HyperV-Lab.ps1 -ISO '<path>\WindowsServer.iso'` **or** `00-Create-VirtualBox-Lab.bat "<path>\WindowsServer.iso"` | Windows **host** (admin for Hyper-V) → creates the VMs. For the 3rd VM (step 3), Hyper-V: add `-VMs OLDDC,NEWDC1,NEWDC2 -RAM 2048MB`. If it fails: [manual VM setup](TROUBLESHOOTING.en.md#manual-vm-setup) |
| 1 | `01-New-SourceForest.ps1` | Source VM → forest `OLD.LOCAL` (reboot) |
| 2 | `01-New-TargetForest.ps1` | Target VM → forest `NEW.LOCAL` (reboot) |
| 3 | `02-Add-SecondTargetDC.ps1` *(optional)* | 3rd VM joined to `NEW.LOCAL` → `DC2` (reboot) |
| 4 | `03-Populate-And-SimulateMigration.ps1 -Role Source` | Source DC |
| 5 | `03-Populate-And-SimulateMigration.ps1 -Role Target` | Target DC (creates the `RC4_ONLY` state) |
| 5b | `04-Build-Scenario.ps1 -Role Source` then `-Role Target` *(optional)* | Source DC then target DC: realistic scenario with populations **C** (recoverable) and **B** (irreducible) |
| 6 | Follow [`../docs/METHOD.en.md`](../docs/METHOD.en.md) §6 → §9 | IFM, dry-run, injection, AES logon proof, (optional) 2-DC cycle |
| 99 | `99-Remove-HyperV-Lab.ps1` then `-Execute` | **Host** (admin) → deletes the lab VMs, their disks (checkpoints included) and their folders. **Dry-run by default.** `-IncludeSwitches` also removes the `adlab` switch. Step 0 then rebuilds a clean lab |

> 🔑 **Lab account password.** No password is written in the scripts: `03`, `04` (and `New-LabUsers`) **prompt for it at launch** (masked input). Enter **the same one** on the source and target sides, otherwise the logon proof fails. To automate: `-Password (Read-Host -AsSecureString)`.

At the end you have **anonymized evidence** (`Show-KeyState` captures `RC4_ONLY → AES_OK`, injection summary, AES-256 `klist`, event `4768` etype `0x12`, `replsummary`) **tied to no real environment** — enough to document and illustrate the method.
