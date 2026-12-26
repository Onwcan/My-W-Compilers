<#
.SYNOPSIS
  Tests the Microsoft Store package: installs it, runs all tests with it, removes it.

.DESCRIPTION
  For a package that make-msix.ps1 made with its test identity. Such a package isn't
  signed, so Windows installs it only for an administrator and only in a test. Made for
  CI and test PCs: it changes the PC that it runs on.
  Works in Windows PowerShell 5.1. Exits with 1 if a test fails.

.EXAMPLE
  powershell -File .\test-msix.ps1 -Package C:\t\My_W_Compilers-0.2.0-store.msix -Work C:\t\work
#>
param(
    [Parameter(Mandatory = $true)] [string] $Package,
    [Parameter(Mandatory = $true)] [string] $Work,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$name = 'Onwcan.MyWCompilers.Test'
$local = $env:LOCALAPPDATA
$alias = "$local\Microsoft\WindowsApps\mywc.exe"
$env:PATH = "$local\Microsoft\WindowsApps;$env:PATH" # on a normal PC it is there already
New-Item -ItemType Directory -Force $Work | Out-Null
$Work = (Resolve-Path $Work).Path
$script:failed = 0
$rows = New-Object System.Collections.Generic.List[string]

function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    if (-not $Pass) { $script:failed++ }
    $Detail = ($Detail -replace '\s+', ' ').Trim()
    Write-Host ("[{0}] {1}: {2}" -f $(if ($Pass) { 'PASS' } else { 'FAIL' }), $Name, $Detail)
    $rows.Add("| $Name | $(if ($Pass) { 'pass' } else { '**FAIL**' }) | $($Detail -replace '\|', '\|') |")
}

# Everything that the commands write, as one line. A program that doesn't start is a result
# too. The exit code is in $LASTEXITCODE.
function Get-Text([scriptblock] $Commands) {
    $ErrorActionPreference = 'Continue' # an error output of a program is no error here
    $global:LASTEXITCODE = -1
    try { "$(& $Commands 2>&1)" } catch { "$_" }
}

if (Get-AppxPackage $name) { throw "$name is installed already" }
$hadFolder = Test-Path "$local\My_W_Compilers" # from another mywc on this PC
$clock = [Diagnostics.Stopwatch]::StartNew()
Add-AppxPackage -Path $Package -AllowUnsigned
$app = Get-AppxPackage $name
Add-Result 'install' ([bool] $app) "$($clock.ElapsedMilliseconds) ms, $($app.PackageFullName), $($app.InstallLocation)"

try {
    $there = @(Get-ChildItem "$local\Microsoft\WindowsApps" -Filter 'mywc*.exe' -Force | ForEach-Object { $_.Name })
    Add-Result 'both commands are there' ($there -contains 'mywc.exe' -and $there -contains 'mywcpp.exe') ($there -join ', ')

    # Programs that users build and run must not notice that mywc comes from a package.
    Copy-Item "$PSScriptRoot\src\package.c" $Work
    $file = "$local\mywc-msix-test.txt"
    Remove-Item $file -ErrorAction SilentlyContinue
    Push-Location $Work
    try {
        $text = Get-Text { & $alias run package.c -- $file }
        Add-Result 'run: a program starts' ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE $text"
        Add-Result 'run: the program is not part of the package' ($text -match 'package: none') $text
        # This script is not part of the package, so it sees only what is really there.
        Add-Result 'run: files below AppData are where they should be' (Test-Path $file) $file
        $elsewhere = @(Get-ChildItem "$local\Packages\$($app.PackageFamilyName)" -Recurse -Filter 'mywc-msix-test.txt' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        Add-Result 'run: and nowhere else' ($elsewhere.Count -eq 0) ($elsewhere -join ', ')

        $cache = "$local\Packages\$($app.PackageFamilyName)\LocalCache\My_W_Compilers\cache"
        $exe = @(Get-ChildItem $cache -Recurse -Filter 'package.exe' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        Add-Result 'run: the cache is in the folder of the package' ($exe.Count -eq 1) "$exe"

        $text = Get-Text { & $alias package.c -o package; & .\package.exe }
        Add-Result 'a finished program is not part of the package' ($text -match 'package: none') $text

        # An editor starts gdb and gcc by their full paths.
        $text = Get-Text { & "$($app.InstallLocation)\toolchain\bin\gdb.exe" --version }
        Add-Result 'others can start gdb.exe' ($text -match 'GNU gdb') "exit $LASTEXITCODE $text"

        $text = Get-Text { & $alias doctor }
        Add-Result 'doctor' ($text -match 'mywc is on PATH' -and $text -match 'GCC \S+ works') $text
    } finally {
        Pop-Location
        Remove-Item $file -ErrorAction SilentlyContinue
    }

    # All tests of the zip, in a process of their own because they change its variables.
    $options = @('-Install', $app.InstallLocation, '-PackageFamily', $app.PackageFamilyName, '-Work', "$Work\all")
    if ($Summary) { $options += '-Summary', $Summary }
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$PSScriptRoot\run-tests.ps1" $options | Out-Host
    Add-Result 'all tests of the zip' ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
} catch {
    Add-Result 'the test itself' $false "$_"
} finally {
    if ($app) { $app | Remove-AppxPackage }
}
Add-Result 'remove: the package is gone' (-not (Get-AppxPackage $name) -and -not (Get-ChildItem $alias -Force -ErrorAction SilentlyContinue)) $name
$folders = @("$local\Packages\$($app.PackageFamilyName)")
if (-not $hadFolder) { $folders += "$local\My_W_Compilers" }
# Windows may need a moment to delete the files.
for ($i = 0; $i -lt 20 -and (Test-Path $folders[0]); $i++) { Start-Sleep -Milliseconds 500 }
$left = @($folders | Where-Object { Test-Path $_ })
Add-Result 'remove: nothing is left' ($left.Count -eq 0) "left: $($left -join ', ')"

$total = "$($rows.Count - $script:failed) of $($rows.Count) tests of the Store package passed"
Write-Host "`n$total"
if ($Summary) {
    [IO.File]::AppendAllText($Summary, (@("### $total", '', '| Test | Result | Detail |', '|---|---|---|') + $rows -join "`n") + "`n")
}
exit [int] ($script:failed -gt 0)
