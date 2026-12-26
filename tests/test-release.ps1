<#
.SYNOPSIS
  Tests the zip of a release on a clean Windows 11, as someone who downloaded it.

.DESCRIPTION
  Unpacks the zip, marks its files as downloaded from the internet (as File Explorer does),
  and runs both test scripts of this repository on it: toolchain\test\run-tests.ps1 with
  -CleanPC, then tests\run-tests.ps1. Changes no settings. Needs only this repository's
  tests and toolchain\test folders and the PowerShell that comes with Windows. Exits with
  1 if a test fails.

  Smart App Control blocks unsigned programs where it is on, so an unsigned zip can't be
  tested there. This script says so and stops.

.PARAMETER Zip
  My_W_Compilers-<version>-x64.zip.

.PARAMETER Out
  An empty or new folder. result.txt in it has the outcome; the .txt and .md files next to
  it have the details.

.EXAMPLE
  powershell -ExecutionPolicy RemoteSigned -File tests\test-release.ps1 -Zip My_W_Compilers-0.1.0-x64.zip -Out C:\t
#>
param(
    [Parameter(Mandatory = $true)] [string] $Zip,
    [Parameter(Mandatory = $true)] [string] $Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$repo = Split-Path $PSScriptRoot
$Zip = (Resolve-Path $Zip).Path
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path
$result = Join-Path $Out 'result.txt'

function Write-Result([string] $Text) {
    Write-Host $Text
    [IO.File]::AppendAllText($result, "$Text`r`n")
}

$os = Get-CimInstance Win32_OperatingSystem
$user = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
$policy = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction SilentlyContinue
$state = if ($policy -and $policy.PSObject.Properties['VerifiedAndReputablePolicyState']) { [int] $policy.VerifiedAndReputablePolicyState } else { 0 }
Write-Result "zip:               $(Split-Path $Zip -Leaf), SHA-256 $((Get-FileHash $Zip -Algorithm SHA256).Hash.ToLowerInvariant())"
Write-Result "Windows:           $($os.Caption), build $($os.BuildNumber)"
Write-Result "Smart App Control: $(@('off', 'on', 'evaluation mode')[$state])"
Write-Result "admin rights:      $($user.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))"

# As File Explorer unpacks a download: every file remembers that it came from the internet.
$install = Join-Path $Out 'My_W_Compilers'
if (Test-Path $install) { throw "$install is there already. Use a new folder for -Out." }
& "$env:SystemRoot\System32\tar.exe" -xf $Zip -C $Out
if ($LASTEXITCODE -ne 0) { throw "can't unpack $Zip" }
Get-ChildItem $install -Recurse -File | ForEach-Object {
    Set-Content -LiteralPath $_.FullName -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
}

if ($state -eq 1 -and (Get-AuthenticodeSignature "$install\bin\mywc.exe").Status -ne 'Valid') {
    Write-Result 'NOT TESTED: Smart App Control is on and the files are not signed. Leave it on, and test on another PC.'
    exit 1
}

# Runs one test script in a PowerShell of its own and returns whether all its tests passed.
function Invoke-Tests([string] $Name, [string] $Script, [string[]] $Arguments) {
    Write-Host "`n--- $Name ---"
    $all = @('-NoProfile', '-ExecutionPolicy', 'RemoteSigned', '-File', $Script) + $Arguments +
       @('-Work', (Join-Path $Out "work-$Name"), '-Summary', (Join-Path $Out "$Name.md"))
    $ErrorActionPreference = 'Continue'
    & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @all 2>&1 |
        ForEach-Object { "$_" } | Tee-Object -FilePath (Join-Path $Out "$Name.txt") | Out-Host
    $code = $LASTEXITCODE
    $lines = @(Get-Content (Join-Path $Out "$Name.txt"))
    foreach ($line in $lines) { if ($line -match '^\[FAIL\]') { Write-Result "  $line" } }
    # The last line of the two scripts: "75 of 75 tests passed" or "36 tests, 0 failed".
    $total = @($lines -match '^\d+ (of \d+ tests passed|tests, \d+ failed)$')
    Write-Result "$($Name): $(if ($total) { $total[-1] } else { "stopped early, see $Name.txt" })"
    return $code -eq 0 -and $total.Count -eq 1
}

$ok = Invoke-Tests 'toolchain' "$repo\toolchain\test\run-tests.ps1" @('-Toolchain', "$install\toolchain", '-CleanPC')
$ok = (Invoke-Tests 'mywc' "$repo\tests\run-tests.ps1" @('-Install', $install)) -and $ok
Write-Result $(if ($ok) { 'PASSED' } else { 'FAILED' })
exit [int](-not $ok)
