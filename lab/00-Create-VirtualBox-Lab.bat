@echo off
REM ============================================================================
REM  Phase 0 — Lab VirtualBox (cote HOTE Windows).
REM  Cree les VMs et le reseau INTERNE isole. A lancer dans cmd.exe sur l'hote.
REM
REM  VBoxManage doit etre dans le PATH. Sinon, en haut d'une session cmd :
REM     set PATH=%PATH%;C:\Program Files\Oracle\VirtualBox
REM
REM  NIC1 = reseau interne "adlab" (isole : c'est la ou vivent OLD.LOCAL / NEW.LOCAL)
REM  NIC2 = NAT (Internet, juste pour installer DSInternals + recuperer le depot ;
REM         desactivable ensuite pour un lab 100% isole).
REM ============================================================================

REM ----------------------- A ADAPTER -----------------------
set "ISO=C:\ISO\WindowsServer2022_Eval.iso"
set "VMDIR=%USERPROFILE%\VirtualBox VMs"
set "OSTYPE=Windows2022_64"
REM  (si VBoxManage ne connait pas Windows2022_64 : essaie Windows2019_64. Liste : VBoxManage list ostypes)
set "NET=adlab"
set "RAM=2560"
set "DISK=40000"
REM ---------------------------------------------------------

call :makevm OLDDC
call :makevm NEWDC1
REM  --- 3e VM (cycle complet, optionnelle). Si tu la veux, baisse RAM a 2048 et decommente : ---
REM set "RAM=2048"
REM call :makevm NEWDC2

echo.
echo ============================================================================
echo  Termine. Etapes suivantes :
echo   1) Demarre chaque VM, installe Windows Server (Desktop Experience),
echo      definis le mot de passe Administrateur.
echo   2) Configure l'IP statique du reseau interne (voir le message qui accompagne).
echo   3) Suis lab\README.md : scripts 01 -^> 03, puis docs\METHOD.md.
echo ============================================================================
goto :eof

:makevm
set "VM=%~1"
echo === Creation de %VM% ===
VBoxManage createvm --name "%VM%" --ostype %OSTYPE% --register
VBoxManage modifyvm "%VM%" --memory %RAM% --cpus 2 --vram 33 --graphicscontroller vmsvga --firmware bios --rtcuseutc on
VBoxManage modifyvm "%VM%" --nic1 intnet --intnet1 "%NET%" --nictype1 82540EM --cableconnected1 on
VBoxManage modifyvm "%VM%" --nic2 nat --nictype2 82540EM --cableconnected2 on
VBoxManage createhd --filename "%VMDIR%\%VM%\%VM%.vdi" --size %DISK% --variant Standard
VBoxManage storagectl "%VM%" --name "SATA" --add sata --controller IntelAhci --portcount 2
VBoxManage storageattach "%VM%" --storagectl "SATA" --port 0 --device 0 --type hdd --medium "%VMDIR%\%VM%\%VM%.vdi"
VBoxManage storageattach "%VM%" --storagectl "SATA" --port 1 --device 0 --type dvddrive --medium "%ISO%"
VBoxManage modifyvm "%VM%" --boot1 dvd --boot2 disk --boot3 none --boot4 none
echo.
goto :eof
