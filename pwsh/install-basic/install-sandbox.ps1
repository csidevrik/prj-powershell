# install-sandbox.ps1 - Setup basico pensado para Windows Sandbox
#
# Uso (dentro de la Sandbox, PowerShell como administrador):
#   powershell -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/csidevrik/prj-powershell/main/pwsh/install-basic/install-sandbox.ps1 | iex"
#
# Variables de entorno opcionales (con irm | iex no se pueden pasar parametros):
#   $env:INSTALL_OPTION = "1|2|3|4"   -> salta el menu (1 Full, 2 Essential, 3 Custom, 4 Listar)
#   $env:INSTALL_PROFILE = "Sandbox|Standalone|Domain" -> fuerza el perfil detectado
#
# Diferencias con install.ps1:
#   - Detecta el entorno (Sandbox / VM independiente / Dominio) y avisa
#   - Winget: instala via modulo Microsoft.WinGet.Client, con respaldo por zip de dependencias
#   - Si no hay winget, DETIENE el script con un mensaje claro (no sigue al menu)
#   - No intenta OpenSSH ni Developer Mode en Sandbox (necesitan Windows Update / no persisten)
#   - Muestra el error real de cada paso, no lo oculta

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'   # acelera Invoke-WebRequest
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Script:Profile = "Standalone"
$Script:WingetExe = $null

# ---------- Salida ----------
function Log-Ok   { param($m) Write-Host "[OK] $m" -ForegroundColor Green }
function Log-Info { param($m) Write-Host "[..] $m" -ForegroundColor Yellow }
function Log-Warn { param($m) Write-Host "[!!] $m" -ForegroundColor DarkYellow }
function Log-Err  { param($m) Write-Host "[XX] $m" -ForegroundColor Red }
function Log-Box  {
    param([string]$Text, [ConsoleColor]$Color = 'Cyan')
    $line = "=" * 60
    Write-Host ""; Write-Host $line -ForegroundColor $Color
    Write-Host " $Text" -ForegroundColor $Color
    Write-Host $line -ForegroundColor $Color; Write-Host ""
}

# ---------- Deteccion de entorno ----------
function Get-EnvironmentProfile {
    if ($env:INSTALL_PROFILE -in @('Sandbox','Standalone','Domain')) { return $env:INSTALL_PROFILE }
    if ($env:USERNAME -eq 'WDAGUtilityAccount') { return 'Sandbox' }
    $cs = Get-CimInstance Win32_ComputerSystem
    if ($cs.PartOfDomain) { return 'Domain' }
    return 'Standalone'
}

function Test-Prerequisites {
    $os = Get-CimInstance Win32_OperatingSystem
    $Script:Profile = Get-EnvironmentProfile
    Log-Ok "SO: $($os.Caption) ($($os.Version))"
    Log-Ok "Perfil detectado: $Script:Profile"

    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { Log-Err "Ejecuta PowerShell como Administrador"; return $false }
    Log-Ok "Privilegios de administrador"

    if ($Script:Profile -ne 'Sandbox') {
        Log-Warn "Este script esta afinado para Sandbox. En '$Script:Profile' usa install.ps1 (o espera la version dedicada)."
    }

    # Conectividad: sin red no hay nada que hacer
    try {
        Invoke-WebRequest -Uri "https://github.com" -Method Head -UseBasicParsing -TimeoutSec 10 | Out-Null
        Log-Ok "Conectividad a internet"
    } catch {
        Log-Err "Sin acceso a https://github.com: $($_.Exception.Message)"
        if ($Script:Profile -eq 'Domain') { Log-Warn "En dominio puede ser un proxy: revisa 'netsh winhttp show proxy'" }
        return $false
    }
    return $true
}

# ---------- Winget ----------
function Update-EnvironmentPath {
    $env:Path = [Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [Environment]::GetEnvironmentVariable("Path","User")
}

function Find-Winget {
    $cmd = Get-Command winget -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    # Instalacion AllUsers: no siempre esta en PATH de inmediato
    $found = Get-ChildItem "$env:ProgramFiles\WindowsApps\Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe\winget.exe" -ErrorAction SilentlyContinue |
             Sort-Object FullName -Descending | Select-Object -First 1
    if ($found) { return $found.FullName }
    return $null
}

function Install-WingetViaModule {
    Log-Info "Metodo 1: modulo Microsoft.WinGet.Client + Repair-WinGetPackageManager"
    try {
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -ErrorAction Stop | Out-Null
        Install-Module -Name Microsoft.WinGet.Client -Force -Repository PSGallery -Scope AllUsers -AllowClobber -ErrorAction Stop
        Import-Module Microsoft.WinGet.Client -ErrorAction Stop
        Repair-WinGetPackageManager -AllUsers -Force -Latest -ErrorAction Stop
        return $true
    } catch {
        Log-Warn "Metodo 1 fallo: $($_.Exception.Message)"
        return $false
    }
}

function Install-WingetViaBundle {
    Log-Info "Metodo 2: msixbundle + zip de dependencias oficial"
    $work = Join-Path $env:TEMP "winget-bootstrap"
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $base = "https://github.com/microsoft/winget-cli/releases/latest/download"
    try {
        $bundle = Join-Path $work "DesktopAppInstaller.msixbundle"
        $depZip = Join-Path $work "DesktopAppInstaller_Dependencies.zip"
        Invoke-WebRequest "$base/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle" -OutFile $bundle -UseBasicParsing -ErrorAction Stop
        Invoke-WebRequest "$base/DesktopAppInstaller_Dependencies.zip" -OutFile $depZip -UseBasicParsing -ErrorAction Stop
        Expand-Archive $depZip -DestinationPath (Join-Path $work "deps") -Force
        $deps = Get-ChildItem (Join-Path $work "deps\x64") -Filter *.appx | Select-Object -ExpandProperty FullName
        Add-AppxPackage -Path $bundle -DependencyPath $deps -ErrorAction Stop
        return $true
    } catch {
        Log-Warn "Metodo 2 fallo: $($_.Exception.Message)"
        return $false
    }
}

function Install-Winget {
    $Script:WingetExe = Find-Winget
    if ($Script:WingetExe) { Log-Ok "Winget disponible: $Script:WingetExe"; return $true }

    Log-Info "Winget no esta instalado, intentando instalarlo..."
    foreach ($method in @(${function:Install-WingetViaModule}, ${function:Install-WingetViaBundle})) {
        & $method | Out-Null
        Update-EnvironmentPath
        $Script:WingetExe = Find-Winget
        if ($Script:WingetExe) { break }
    }

    if (-not $Script:WingetExe) { return $false }
    Log-Ok "Winget instalado: $Script:WingetExe"
    & $Script:WingetExe source update 2>&1 | Out-Null
    return $true
}

# ---------- OpenSSH (solo fuera de Sandbox) ----------
function Setup-OpenSSHClient {
    if ($Script:Profile -eq 'Sandbox') {
        Log-Info "OpenSSH Client omitido en Sandbox (requiere Windows Update, que suele no estar disponible)"
        return
    }
    try {
        $cap = Get-WindowsCapability -Online -Name "OpenSSH.Client~~~~0.0.1.0" -ErrorAction Stop
        if ($cap.State -ne 'Installed') {
            Add-WindowsCapability -Online -Name "OpenSSH.Client~~~~0.0.1.0" -ErrorAction Stop | Out-Null
        }
        Log-Ok "OpenSSH Client listo"
    } catch {
        Log-Warn "OpenSSH Client no disponible: $($_.Exception.Message)"
    }
}

# ---------- Catalogo ----------
function Get-AvailablePackages {
    param([string]$Mode = "FULL")
    # Version de Python configurable: $env:PYTHON_VERSION = "3.13" (debe existir como Python.Python.<ver> en winget)
    $pyVer = if ($env:PYTHON_VERSION) { $env:PYTHON_VERSION } else { "3.12" }
    $pkgs = @(
        @{ Id="Git.Git";               Name="Git";              Cmd="git --version";    Critical=$true  },
        @{ Id="Python.Python.$pyVer";  Name="Python $pyVer";    Cmd="python --version"; Critical=$true  },
        @{ Id="GoLang.Go";             Name="Go";               Cmd="go version";       Critical=$false },
        # Rustup instala el toolchain, pero para compilar con el target MSVC hacen falta
        # los Build Tools de Visual Studio (varios GB). Por eso no es critico.
        @{ Id="Rustlang.Rustup";       Name="Rust (rustup)";    Cmd="rustc --version";  Critical=$false }
    )
    if ($Mode -eq "ESSENTIAL") { return $pkgs }
    $pkgs += @(
        @{ Id="Microsoft.VisualStudioCode"; Name="VS Code";          Cmd="code --version"; Critical=$false },
        @{ Id="Microsoft.WindowsTerminal";  Name="Windows Terminal"; Cmd="";               Critical=$false },
        @{ Id="Microsoft.PowerShell";       Name="PowerShell 7";     Cmd="pwsh --version"; Critical=$false },
        @{ Id="Google.Chrome";              Name="Chrome";           Cmd="";               Critical=$false },
        @{ Id="Mozilla.Firefox";            Name="Firefox";          Cmd="";               Critical=$false },
        @{ Id="Nmap.Nmap";                  Name="Nmap";             Cmd="nmap --version"; Critical=$false }
    )
    return $pkgs
}

function Test-ProgramInstalled {
    param([string]$Id)
    & $Script:WingetExe list --id $Id --exact --source winget --accept-source-agreements 2>&1 | Out-Null
    return ($LASTEXITCODE -eq 0)
}

# ---------- Menu ----------
function Get-InstallOption {
    if ($env:INSTALL_OPTION -in @('1','2','3','4')) {
        Log-Info "Opcion tomada de INSTALL_OPTION: $env:INSTALL_OPTION"
        return $env:INSTALL_OPTION
    }
    Log-Box "Installation Preferences" Yellow
    Write-Host "  [1] Full Installation (todos los paquetes)"
    Write-Host "  [2] Essential Only (Git, Python, Go, Rust)"
    Write-Host "  [3] Custom Selection"
    Write-Host "  [4] Mostrar instalados y salir"
    Write-Host ""
    do {
        $c = (Read-Host "Opcion (1-4, default: 2)").Trim()
        if ($c -eq "") { $c = "2" }   # en Sandbox el default seguro es lo minimo
    } while ($c -notin @("1","2","3","4"))
    return $c
}

function Get-CustomSelection {
    $all = Get-AvailablePackages -Mode FULL
    Log-Box "Custom Selection" Cyan
    for ($i = 0; $i -lt $all.Count; $i++) { Write-Host ("  [{0}] {1}" -f ($i+1), $all[$i].Name) }
    Write-Host ""
    $in = Read-Host "Numeros separados por coma (ej: 1,2,4) o 'A' para todos"
    if ($in -match '^\s*[Aa]\s*$') { return $all }
    $sel = @($in -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+$' } |
             ForEach-Object { [int]$_ - 1 } | Where-Object { $_ -ge 0 -and $_ -lt $all.Count } | ForEach-Object { $all[$_] })
    if ($sel.Count -eq 0) { Log-Warn "Seleccion invalida, no se instalara nada."; return @() }
    return $sel
}

# ---------- Instalacion ----------
function Install-Packages {
    param([array]$Packages)
    $res = @{ Success=@(); Failed=@(); Skipped=@() }

    foreach ($p in $Packages) {
        if (Test-ProgramInstalled -Id $p.Id) {
            Log-Ok "$($p.Name) ya instalado"
            $res.Success += $p.Name
            continue
        }
        $ok = $false
        for ($try = 1; $try -le 2 -and -not $ok; $try++) {
            Log-Info "Instalando $($p.Name) (intento $try/2)..."
            & $Script:WingetExe install --id $p.Id --exact --source winget --silent `
                --accept-source-agreements --accept-package-agreements | Out-Host
            Update-EnvironmentPath
            $ok = Test-ProgramInstalled -Id $p.Id
        }
        if ($ok)              { Log-Ok $p.Name; $res.Success += $p.Name }
        elseif ($p.Critical)  { Log-Err $p.Name; $res.Failed  += $p.Name }
        else                  { Log-Warn $p.Name; $res.Skipped += $p.Name }
    }
    return $res
}

# ---------- MAIN ----------
Log-Box "Windows Quick Setup - Sandbox edition" Cyan

if (-not (Test-Prerequisites)) { return }

if (-not (Install-Winget)) {
    Log-Err "No se pudo instalar winget. Se detiene el script (sin winget no hay paquetes que instalar)."
    Log-Info "Revisa los mensajes de 'Metodo 1' y 'Metodo 2' arriba para ver la causa real."
    return
}

Setup-OpenSSHClient

$option = Get-InstallOption
switch ($option) {
    "4" {
        Log-Info "Estado de los paquetes:"
        foreach ($p in Get-AvailablePackages -Mode FULL) {
            if (Test-ProgramInstalled -Id $p.Id) { Log-Ok "$($p.Name): instalado" } else { Log-Warn "$($p.Name): no instalado" }
        }
        return
    }
    "2" { $list = Get-AvailablePackages -Mode ESSENTIAL }
    "3" { $list = Get-CustomSelection }
    default { $list = Get-AvailablePackages -Mode FULL }
}

if (-not $list -or $list.Count -eq 0) { Log-Warn "Nada que instalar."; return }

$r = Install-Packages -Packages $list

Log-Box "Resumen" Cyan
if ($r.Success.Count) { Log-Ok   "Instalados: $($r.Success -join ', ')" }
if ($r.Skipped.Count) { Log-Warn "Omitidos (no criticos): $($r.Skipped -join ', ')" }
if ($r.Failed.Count)  { Log-Err  "Fallaron (criticos): $($r.Failed -join ', ')" }
Log-Info "Abre una nueva ventana de PowerShell para refrescar el PATH."
