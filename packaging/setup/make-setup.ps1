<#
.SYNOPSIS
  Makes the installer from a finished My_W_Compilers folder.

.DESCRIPTION
  Works in Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Folder
  The finished folder, the one that holds bin\mywc.exe. It isn't changed.

.PARAMETER Out
  Gets the installer.

.PARAMETER Inno
  The folder of Inno Setup 7. Without it, this script downloads Inno Setup, checks it, and
  unpacks it into a subfolder of -Out. It doesn't install anything on this PC.

.PARAMETER Fast
  Compresses less, for a trial.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Folder,
    [Parameter(Mandatory = $true)] [string] $Out,
    [string] $Inno = '',
    [switch] $Fast
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$innoVersion = '7.1.1'
$innoHash = '8a5a6711c3766a6e5fb74f280ba0e3551e719ce94538d901fdbd1f8f9920b3f0'

$repo = Split-Path (Split-Path $PSScriptRoot)
$Folder = (Resolve-Path $Folder).Path.TrimEnd('\')
$Out = (New-Item -ItemType Directory -Force $Out).FullName
$version = [regex]::Match((Get-Content "$repo\crates\mywc\Cargo.toml" -Raw), '(?m)^version = "([^"]+)"').Groups[1].Value
if (-not (Test-Path "$Folder\bin\mywc.exe")) { throw "$Folder has no bin\mywc.exe" }

if (-not $Inno) {
    $Inno = "$Out\inno"
    $download = "$Out\innosetup-$innoVersion-x64.exe"
    $address = "https://github.com/jrsoftware/issrc/releases/download/is-$($innoVersion -replace '\.', '_')/innosetup-$innoVersion-x64.exe"
    & "$env:SystemRoot\System32\curl.exe" -sSfL --retry 5 --proto '=https' -o $download $address
    if ($LASTEXITCODE -ne 0) { throw "can't download $address" }
    $hash = (Get-FileHash $download -Algorithm SHA256).Hash
    if ($hash -ne $innoHash) { throw "$address has another checksum than expected: $hash" }
    $options = '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER', '/PORTABLE=1', "/DIR=`"$Inno`""
    $p = Start-Process $download -ArgumentList $options -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw "unpacking Inno Setup ended with exit code $($p.ExitCode)" }
    Remove-Item $download
}
$iscc = (Resolve-Path "$Inno\ISCC.exe").Path

# With this list, a newer version knows which files of this one it can delete.
$list = "$Out\installed-files.txt"
$files = Get-ChildItem $Folder -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($Folder.Length + 1) } |
    Where-Object { $_ -ne 'install.ps1' }
[IO.File]::WriteAllLines($list, [string[]] $files)

$options = @('/Qp', "/DVersion=$version", "/DFolder=$Folder", "/DFileList=$list", "/DOut=$Out")
if ($Fast) { $options += '/DFast' }
& $iscc @options "$PSScriptRoot\setup.iss"
if ($LASTEXITCODE -ne 0) { throw "ISCC.exe ended with exit code $LASTEXITCODE" }
Remove-Item $list

$setup = "$Out\My_W_Compilers-$version-x64-setup.exe"
'{0}: {1:N0} MB, SHA-256 {2}' -f $setup, ((Get-Item $setup).Length / 1MB), (Get-FileHash $setup -Algorithm SHA256).Hash.ToLowerInvariant()
