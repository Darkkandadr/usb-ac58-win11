<#
.SYNOPSIS
  Installs, inspects or removes the locally signed USB-AC58 package made by build.ps1.
.DESCRIPTION
  Status     Shows the bound driver and the real USB speed. Changes nothing.
  Install    Trusts the package's certificate, stages the package, checks that Windows ranks it
             first for this adapter, and only then binds it.
  Uninstall  Removes the package, then the certificate. Windows falls back to the next driver it has.
.EXAMPLE
  .\ac58.ps1 Status
#>
param(
    [ValidateSet('Status', 'Install', 'Uninstall')][string]$Action = 'Status',
    [string]$Package                                             # default: .\package next to this script
)
$ErrorActionPreference = 'Stop'
# Set here because Windows PowerShell 5.1 can leave $PSScriptRoot empty inside param()
if (-not $Package) { $Package = Join-Path $PSScriptRoot 'package' }
$HardwareId = 'USB\VID_0B05&PID_19AA'
$Inf = Join-Path $Package 'netrtwlanu.inf'
Add-Type -TypeDefinition ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'src\Ac58Native.cs')))

function Get-Device {
    $d = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object InstanceId -like "$HardwareId\*" | Select-Object -First 1
    if (-not $d) { throw 'No USB-AC58 found. Plug it in and try again.' }
    $d
}
function Get-Property([string]$Key) { (Get-PnpDeviceProperty -InstanceId (Get-Device).InstanceId -KeyName $Key).Data }
function Get-Adapter { Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object PnPDeviceID -like "$HardwareId\*" | Select-Object -First 1 }

# Finds the package's oemNN.inf by content, so it does not depend on the Windows display language
function Get-StoreInf {
    if (-not (Test-Path -LiteralPath $Inf)) { throw "No package in $Package. Run build.ps1 first." }
    $hash = (Get-FileHash -LiteralPath $Inf).Hash
    Get-ChildItem "$env:windir\INF\oem*.inf" | Where-Object { (Get-FileHash -LiteralPath $_.FullName).Hash -eq $hash } | Select-Object -First 1
}
function Test-Bound { $s = Get-StoreInf; [bool]($s -and (Get-Property 'DEVPKEY_Device_DriverInfPath') -eq $s.Name) }

function Get-UsbSpeed {
    $hub = '\\?\' + (Get-Property 'DEVPKEY_Device_Parent').Replace('\', '#') + '#{f18a0e88-c30c-11d0-8815-00a0c906bed8}'
    [Ac58Usb]::Speed($hub, [int](Get-Property 'DEVPKEY_Device_Address'))
}
# The adapter leaves the bus for a moment while it changes speed, so lookups may fail in between
function Wait-Until([scriptblock]$Condition, [int]$Seconds) {
    $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) { try { if (& $Condition) { return $true } } catch {}; Start-Sleep 2 }
    $false
}
function Test-Link {
    $a = Get-Adapter
    if (-not $a -or $a.Status -ne 'Up') { return $false }
    $gw = (Get-NetRoute -InterfaceIndex $a.ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Select-Object -First 1).NextHop
    [bool]($gw -and (Test-Connection -ComputerName $gw -Count 2 -Quiet -ErrorAction SilentlyContinue))
}

function Read-Manifest {
    $path = Join-Path $Package 'manifest.json'
    if (-not (Test-Path -LiteralPath $path)) { throw "No package in $Package. Run build.ps1 first." }
    $m = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($m.Thumbprint -notmatch '^[0-9A-F]{40}$') { throw 'manifest.json has no valid thumbprint.' }
    $m
}
function Remove-Package($Manifest) {
    $s = Get-StoreInf
    if ($s) { pnputil /delete-driver $s.Name /uninstall | Out-Host }
    if (Get-StoreInf) { throw 'The package is still in use, so its certificate was kept. Restart Windows and run Uninstall again.' }
    foreach ($store in 'Root', 'TrustedPublisher') {
        Get-ChildItem "Cert:\LocalMachine\$store" | Where-Object Thumbprint -eq $Manifest.Thumbprint | Remove-Item
    }
    Write-Host 'Package and certificate removed.'
}

function Show-Status {
    $a = Get-Adapter
    $speed = @{ 0 = 'low speed'; 1 = 'full speed'; 2 = 'USB 2.0 (480 Mbps)'; 3 = 'USB 3.x (SuperSpeed)' }[(Get-UsbSpeed)]
    Write-Host "Driver:    $(Get-Property 'DEVPKEY_Device_DriverVersion') by $(Get-Property 'DEVPKEY_Device_DriverProvider') [$(Get-Property 'DEVPKEY_Device_DriverInfPath')]"
    Write-Host "USB speed: $speed"
    Write-Host "Wi-Fi:     $($a.Status), $($a.LinkSpeed)"
    if (Test-Path -LiteralPath $Inf) { Write-Host "This package is bound: $(Test-Bound)" }
}

if ($Action -eq 'Status') { Show-Status; return }

$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw "$Action needs an elevated PowerShell." }
$manifest = Read-Manifest
if ($Action -eq 'Uninstall') { Remove-Package $manifest; return }

# --- Install
foreach ($f in $manifest.Files.PSObject.Properties) {
    $p = Join-Path $Package $f.Name
    if (-not (Test-Path -LiteralPath $p) -or (Get-FileHash -LiteralPath $p).Hash -ne $f.Value) { throw "$($f.Name) is missing or was changed after the build." }
}
$cert = New-Object Security.Cryptography.X509Certificates.X509Certificate2 (Join-Path $Package 'signer.cer')
if ($cert.Thumbprint -ne $manifest.Thumbprint) { throw 'signer.cer does not match the manifest.' }
$device = Get-Device
$wasOnline = Wait-Until { Test-Link } 10

Write-Host '[1/4] Trusting the local certificate and staging the package. The active driver does not change yet.'
foreach ($name in 'Root', 'TrustedPublisher') {
    $store = New-Object Security.Cryptography.X509Certificates.X509Store $name, 'LocalMachine'
    $store.Open('ReadWrite'); $store.Add($cert); $store.Close()
}
pnputil /add-driver $Inf | Out-Host
$staged = Get-StoreInf
if (-not $staged) { Remove-Package $manifest; throw 'Windows rejected the package. The active driver was not changed.' }

Write-Host '[2/4] Checking which driver Windows prefers.'
# Structured output, because the text form is translated on non-English Windows
[xml]$x = (pnputil /enum-devices /instanceid $device.InstanceId /drivers /format xml) -join "`n"
$best = $x.SelectSingleNode("//MatchingDrivers/*[starts-with(Status, 'BestRanked')]")
$bestName = if ($best) { $best.GetAttribute('DriverName') }
Write-Host "      Preferred: $bestName, this package: $($staged.Name)"
if ($bestName -ne $staged.Name) { Remove-Package $manifest; throw 'Windows prefers another driver. The active driver was not changed.' }

Write-Host '[3/4] Binding the driver. Wi-Fi drops while the adapter restarts and moves to USB 3.'
$description = ''
$reboot = [Ac58Driver]::Bind($device.InstanceId, $staged.FullName, $true, [ref]$description)
Write-Host "      $description"
if (-not (Wait-Until { (Get-UsbSpeed) -eq 3 } 45)) { Write-Host '      Still on USB 2.0. That is normal in a USB 2.0 port.' }
$online = if ($wasOnline) { Wait-Until { Test-Link } 90 } else { $null }

Write-Host '[4/4] Checking that Windows kept the driver.'
Start-Sleep 5
if (-not (Wait-Until { Test-Bound } 15)) { throw 'Windows switched to another driver. Run Uninstall to remove this package.' }
if ($wasOnline -and -not $online) { Write-Warning 'Wi-Fi did not come back. Replug the adapter. If that does not help, run Uninstall.' }
if ($reboot) { Write-Warning 'Windows asks for a restart to finish.' }
Show-Status
