<#
.SYNOPSIS
  Builds a locally signed driver package for the ASUS USB-AC58 from Realtek's own driver.
.DESCRIPTION
  Takes Realtek driver 1030.52.1216.2025 (downloaded by you from the Microsoft Update Catalog),
  checks every file against a pinned SHA-256, and writes a package whose INF lists only
  USB\VID_0B05&PID_19AA. The driver binaries are copied unmodified. The catalog is signed with a
  certificate created on this PC, and its private key is deleted right after signing.
  Nothing is installed and no administrator rights are needed.
.EXAMPLE
  .\build.ps1 -Source C:\Downloads\driver.cab
#>
param(
    [Parameter(Mandatory)][string]$Source,                       # .cab file or folder with the extracted driver
    [string]$OutDir                                              # default: .\package next to this script
)
$ErrorActionPreference = 'Stop'
# Set here because Windows PowerShell 5.1 can leave $PSScriptRoot empty inside param()
if (-not $OutDir) { $OutDir = Join-Path $PSScriptRoot 'package' }

# SHA-256 of the files in the Microsoft Update Catalog package
$Pinned = @{
    'netrtwlanu.inf'    = '341AFBC5EB4FF1663F6E8BB1776377F2ACD11A917F82DE953FACEE9496E89161'
    'rtwlanu.sys'       = 'D6BD2D1AC1251684856D2A6674499881EBD1139D4F1E2F6FB3BC41DA40C8034E'
    'RTUWPSrvcMain.exe' = 'BB5338A282F5B2F44A5B4262F780AF2C358261FC921D6C711A5DCB33D400B0C7'
    'RTUWPSrvcLib.dll'  = '39A6DA4A7B9D5CFB121039F4A79DC6A1E08DE4CD330FA8AC5C133AB4F988E5F4'
    'RTUWPUsbSwExt.dll' = '31413029BB7020B49C866BF806A34A5A173C6C5DE159F260DA2195F5D31CCB46'
    'RTUWPWlanExt.dll'  = '5E4AE1555BE8E6084CDF703D60F5975E8C9714360F7C0968C432FFE9363DB4F3'
}
$Binaries = $Pinned.Keys | Where-Object { $_ -ne 'netrtwlanu.inf' } | Sort-Object

function Get-SdkTool([string]$Name) {
    $tool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\$Name" -ErrorAction SilentlyContinue |
        Sort-Object { [version]$_.Directory.Parent.Name } | Select-Object -Last 1
    if (-not $tool) { throw "$Name not found. Install the Windows 10/11 SDK (signing tools)." }
    $tool.FullName
}
$makecat = Get-SdkTool 'makecat.exe'
$signtool = Get-SdkTool 'signtool.exe'
if (Test-Path -LiteralPath $OutDir) { throw "$OutDir already exists. Remove it or choose another -OutDir." }

$temp = Join-Path ([IO.Path]::GetTempPath()) ("ac58-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    # --- 1. Source files
    $src = (Resolve-Path -LiteralPath $Source).Path
    if (Test-Path -LiteralPath $src -PathType Leaf) {
        $extracted = Join-Path $temp 'cab'
        New-Item -ItemType Directory -Path $extracted | Out-Null
        & "$env:windir\System32\expand.exe" $src '-F:*' $extracted | Out-Null
        if ($LASTEXITCODE) { throw "Could not extract $src" }
        $src = $extracted
    }
    foreach ($f in $Pinned.Keys) {
        $p = Join-Path $src $f
        if (-not (Test-Path -LiteralPath $p)) { throw "$f is missing from $Source" }
        if ((Get-FileHash -LiteralPath $p).Hash -ne $Pinned[$f]) { throw "$f is not the expected 1030.52.1216.2025 file." }
    }
    Write-Host 'Source files match the pinned hashes.'

    # --- 2. INF: list only this adapter, and do not force USB 2.0
    $script:inf = [IO.File]::ReadAllText((Join-Path $src 'netrtwlanu.inf'), [Text.Encoding]::Unicode).Replace("`r`n", "`n")
    function Edit-Once([string]$Pattern, [scriptblock]$Replace) {
        $m = [regex]::Matches($script:inf, $Pattern)
        if ($m.Count -ne 1) { throw "Expected exactly one match for: $Pattern (found $($m.Count))" }
        $script:inf = $script:inf.Remove($m[0].Index, $m[0].Length).Insert($m[0].Index, (& $Replace $m[0].Value))
    }
    Edit-Once '(?ms)^\[Realtek\.NTamd64\.10\.0\.\.\.16299\]\n.*?(?=^\[)' {
        "[Realtek.NTamd64.10.0...16299]`n%AC58.DeviceDesc% = AC58_USB3.ndi, USB\VID_0B05&PID_19AA`n`n"
    }
    Edit-Once '(?ms)^\[RTL8812bu\.ndi\.NT\]\n.*?(?=^;;-{10,}|^\[(?!RTL8812bu\.ndi\.NT))' {
        param($original)
        $copy = $original.Replace('[RTL8812bu.ndi.NT', '[AC58_USB3.ndi.NT').Replace('ForceU2.reg', 'AC58_UsbAuto.reg')
        $copy.TrimEnd() + "`n`n[AC58_UsbAuto.reg]`nHKR,,ForcedUsbMode,0,`"0`"`n`n" + $original
    }
    Edit-Once '(?m)^Provider\s*=.*$' { "Provider`t= %AC58.Provider%" }
    Edit-Once '(?m)^\[Strings\][^\n]*$' {
        "[Strings]`nAC58.Provider = `"Local AC58 package (Realtek 1030.52)`"`nAC58.DeviceDesc = `"ASUS USB-AC58 (Realtek 1030.52)`""
    }

    $stage = Join-Path $temp 'package'
    New-Item -ItemType Directory -Path $stage | Out-Null
    foreach ($f in $Binaries) { Copy-Item -LiteralPath (Join-Path $src $f) -Destination $stage }
    [IO.File]::WriteAllText((Join-Path $stage 'netrtwlanu.inf'), $script:inf.Replace("`n", "`r`n"), [Text.Encoding]::Unicode)

    # --- 3. Catalog
    $cdf = @('[CatalogHeader]', 'Name=netrtwlanu.cat', "ResultDir=$stage", 'PublicVersion=0x0000001', 'CatalogVersion=2',
        'HashAlgorithms=SHA256', 'EncodingType=0x00010001', 'CATATTR1=0x10010001:OSAttr:2:10.0', '[CatalogFiles]')
    foreach ($f in @('netrtwlanu.inf') + $Binaries) {
        $cdf += "<HASH>$f=$(Join-Path $stage $f)"
        $cdf += "<HASH>${f}ATTR1=0x10010001:File:$f"
    }
    $cdfPath = Join-Path $temp 'package.cdf'
    [IO.File]::WriteAllLines($cdfPath, $cdf, [Text.Encoding]::Default)
    Push-Location $temp
    try { & $makecat $cdfPath | Out-Null } finally { Pop-Location }
    $cat = Join-Path $stage 'netrtwlanu.cat'
    if ($LASTEXITCODE -or -not (Test-Path -LiteralPath $cat)) { throw 'makecat failed.' }

    # --- 4. Sign with a one-time certificate, then delete its private key
    $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=USB-AC58 local driver signing' `
        -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyExportPolicy NonExportable -KeyUsage DigitalSignature `
        -NotAfter (Get-Date).AddYears(10) -CertStoreLocation Cert:\CurrentUser\My -TextExtension @('2.5.29.19={text}ca=false')
    $thumb = $cert.Thumbprint
    try {
        & $signtool sign /q /fd sha256 /sha1 $thumb $cat
        if ($LASTEXITCODE) { throw 'signtool failed.' }
        Export-Certificate -Cert $cert -FilePath (Join-Path $stage 'signer.cer') | Out-Null
    } finally {
        Remove-Item "Cert:\CurrentUser\My\$thumb" -DeleteKey
        # New-SelfSignedCertificate also leaves a public copy in the intermediate store
        Get-ChildItem Cert:\CurrentUser\CA | Where-Object Thumbprint -eq $thumb | Remove-Item
    }
    if (Get-ChildItem Cert:\CurrentUser -Recurse | Where-Object Thumbprint -eq $thumb) { throw 'The signing certificate could not be cleaned up.' }

    # --- 5. Manifest that install checks against
    $hashes = [ordered]@{}
    Get-ChildItem -LiteralPath $stage | Sort-Object Name | ForEach-Object { $hashes[$_.Name] = (Get-FileHash -LiteralPath $_.FullName).Hash }
    [ordered]@{ DriverVersion = '1030.52.1216.2025'; Thumbprint = $thumb; Files = $hashes } |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $stage 'manifest.json') -Encoding UTF8
    Copy-Item -LiteralPath $stage -Destination $OutDir -Recurse
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
Write-Host "Package:                $OutDir"
Write-Host "Certificate thumbprint: $thumb (private key deleted)"
Write-Host 'Next, in an elevated PowerShell: .\ac58.ps1 Install'
