@echo off
setlocal
REM ============================================================================
REM  Phase 0 - Lab VirtualBox (cote HOTE Windows).
REM  Cree les VMs et le reseau INTERNE isole. A lancer dans cmd.exe sur l'hote.
REM
REM  Usage (cmd.exe OU PowerShell, depuis n'importe quel dossier) :
REM     00-Create-VirtualBox-Lab.bat "D:\chemin\vers\WindowsServer2022.iso"
REM  (dans PowerShell : .\00-Create-VirtualBox-Lab.bat "...")
REM  Le chemin est celui du FICHIER .iso, pas du dossier.
REM
REM  VBoxManage est cherche dans le PATH, puis dans le dossier d'installation
REM  par defaut (C:\Program Files\Oracle\VirtualBox) : inutile de se placer
REM  dans ce dossier ni de prefixer les commandes par .\
REM
REM  NIC1 = reseau interne "adlab" (isole : c'est la ou vivent OLD.LOCAL / NEW.LOCAL)
REM  NIC2 = NAT (Internet, juste pour installer DSInternals + recuperer le depot ;
REM         desactivable ensuite pour un lab 100% isole).
REM
REM  Fichier en ASCII + fins de ligne CRLF : avec des fins de ligne LF seules,
REM  cmd.exe peut ne pas trouver les etiquettes (call :makevm).
REM ============================================================================

REM ----------------------- A ADAPTER -----------------------
set "ISO=C:\ISO\WindowsServer2022_Eval.iso"
if not "%~1"=="" set "ISO=%~f1"
set "VMDIR=%USERPROFILE%\VirtualBox VMs"
set "OSTYPE=Windows2022_64"
REM  (si VBoxManage ne connait pas Windows2022_64 : essaie Windows2019_64. Liste : VBoxManage list ostypes)
set "NET=adlab"
set "RAM=2560"
set "DISK=40000"
REM ---------------------------------------------------------

REM  VBoxManage disponible ?
REM  Ordre : PATH, puis variable posee par l'installeur VirtualBox, puis dossier par defaut.
where VBoxManage >nul 2>&1
if errorlevel 1 (
    if defined VBOX_MSI_INSTALL_PATH if exist "%VBOX_MSI_INSTALL_PATH%VBoxManage.exe" set "PATH=%PATH%;%VBOX_MSI_INSTALL_PATH%"
)
where VBoxManage >nul 2>&1
if errorlevel 1 (
    if exist "%ProgramFiles%\Oracle\VirtualBox\VBoxManage.exe" (
        set "PATH=%PATH%;%ProgramFiles%\Oracle\VirtualBox"
    ) else (
        echo [ERREUR] VBoxManage introuvable. Installe VirtualBox ou ajoute son dossier au PATH.
        exit /b 1
    )
)

REM  L'ISO DOIT exister, sinon la VM demarre dans le vide.
if not exist "%ISO%" (
    echo [ERREUR] ISO introuvable : "%ISO%"
    echo          Passe le chemin complet du FICHIER .iso en argument :
    echo          00-Create-VirtualBox-Lab.bat "C:\...\WS_2022.iso"
    exit /b 1
)
if exist "%ISO%\*" (
    echo [ERREUR] "%ISO%" est un DOSSIER. Indique le fichier .iso lui-meme, ex. "%ISO%\WS_2022.iso"
    exit /b 1
)

call :makevm OLDDC || exit /b 1
call :makevm NEWDC1 || exit /b 1
REM  --- 3e VM (cycle complet, optionnelle). Si tu la veux, baisse RAM a 2048 et decommente : ---
REM set "RAM=2048"
REM call :makevm NEWDC2 || exit /b 1

echo.
echo ============================================================================
echo  Termine. Etapes suivantes :
echo   1) Demarre chaque VM, installe Windows Server (Desktop Experience),
echo      definis le mot de passe Administrateur.
echo   2) Configure une IP statique sur la carte du reseau interne "%NET%"
echo      (ex. OLDDC 10.0.0.10, NEWDC1 10.0.0.20, masque 255.255.255.0).
echo   3) Suis lab\README.md : scripts 01 -^> 03, puis docs\METHOD.md.
echo ============================================================================
exit /b 0

:makevm
set "VM=%~1"
echo === Creation de %VM% ===
VBoxManage showvminfo "%VM%" >nul 2>&1
if not errorlevel 1 (
    echo [INFO] %VM% existe deja : ignoree. Pour la recreer : VBoxManage unregistervm "%VM%" --delete
    exit /b 0
)
VBoxManage createvm --name "%VM%" --ostype %OSTYPE% --basefolder "%VMDIR%" --register || goto :fail
REM  --ioapic on : OBLIGATOIRE des que la VM a plus d'un CPU.
VBoxManage modifyvm "%VM%" --memory %RAM% --cpus 2 --ioapic on --vram 33 --graphicscontroller vboxsvga --firmware bios --rtcuseutc on || goto :fail
VBoxManage modifyvm "%VM%" --nic1 intnet --intnet1 "%NET%" --nictype1 82540EM --cableconnected1 on || goto :fail
VBoxManage modifyvm "%VM%" --nic2 nat --nictype2 82540EM --cableconnected2 on || goto :fail
VBoxManage createmedium disk --filename "%VMDIR%\%VM%\%VM%.vdi" --size %DISK% --variant Standard || goto :fail
VBoxManage storagectl "%VM%" --name "SATA" --add sata --controller IntelAhci --portcount 2 || goto :fail
VBoxManage storageattach "%VM%" --storagectl "SATA" --port 0 --device 0 --type hdd --medium "%VMDIR%\%VM%\%VM%.vdi" || goto :fail
VBoxManage storageattach "%VM%" --storagectl "SATA" --port 1 --device 0 --type dvddrive --medium "%ISO%" || goto :fail
VBoxManage modifyvm "%VM%" --boot1 dvd --boot2 disk --boot3 none --boot4 none || goto :fail
echo.
exit /b 0

:fail
echo [ERREUR] Echec pendant la creation de %VM% (voir le message de VBoxManage ci-dessus).
exit /b 1
