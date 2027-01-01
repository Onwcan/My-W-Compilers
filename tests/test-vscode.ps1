<#
.SYNOPSIS
  Tests "mywc init vscode" with the real VS Code and Microsoft's C/C++ extension.

.DESCRIPTION
  Downloads both into the Work folder, and CMake and Ninja with mywc. Sets up a folder with
  single files and a project from "mywc new", and lets VS Code build, run and debug them
  (vscode\test.js). Opens a VS Code window, so it is made for CI. Another
  VS Code on the PC keeps its settings. Works in Windows PowerShell 5.1 and PowerShell 7.
  Exits with 1 if a test fails.

.PARAMETER Commands
  The folder that makes mywc a command: bin in the finished folder.

.PARAMETER Toolchain
  The toolchain folder of this mywc.

.PARAMETER Package
  For the Store package. IntelliSense is only reported there: VS Code can't look up the Store's
  commands, and Windows doesn't let it start the package's gcc.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Commands,
    [Parameter(Mandatory = $true)] [string] $Toolchain,
    [Parameter(Mandatory = $true)] [string] $Work,
    [switch] $Package,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

New-Item -ItemType Directory -Force $Work | Out-Null
$Work = (Resolve-Path $Work).Path
$Commands = (Resolve-Path $Commands).Path
$Toolchain = (Resolve-Path $Toolchain).Path
$code = "$Work\VS Code"
$data = "$Work\data"
$extensions = "$Work\extensions"
$project = "$Work\my project"
$cmake = "$Work\hello"

# Only mywc and Windows on PATH: VS Code must not find another GCC or gdb.
$env:PATH = "$Commands;$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"

New-Item -ItemType Directory -Force $code, "$data\User", $extensions | Out-Null
& "$env:SystemRoot\System32\curl.exe" -fsSL --retry 3 -o "$Work\vscode.zip" 'https://update.code.visualstudio.com/latest/win32-x64-archive/stable'
if ($LASTEXITCODE -ne 0) { throw "VS Code's download failed: curl ended with $LASTEXITCODE" }
& "$env:SystemRoot\System32\tar.exe" -xf "$Work\vscode.zip" -C $code
if ($LASTEXITCODE -ne 0) { throw "VS Code's zip is damaged: tar ended with $LASTEXITCODE" }
$settings = @{
    'telemetry.telemetryLevel' = 'off'
    'update.mode' = 'none'
    'extensions.autoUpdate' = $false
    'security.workspace.trust.enabled' = $false
    'workbench.startupEditor' = 'none'
    'C_Cpp.loggingLevel' = 'Debug'
}
[IO.File]::WriteAllText("$data\User\settings.json", ($settings | ConvertTo-Json))
& "$code\bin\code.cmd" --user-data-dir $data --extensions-dir $extensions --install-extension ms-vscode.cpptools
if ($LASTEXITCODE -ne 0) { throw "the C/C++ extension's installation ended with $LASTEXITCODE" }

Copy-Item "$PSScriptRoot\vscode\project" $project -Recurse
Push-Location $project
try { & "$Commands\mywc.exe" init vscode } finally { Pop-Location }
if ($LASTEXITCODE -ne 0) { throw "mywc init vscode ended with $LASTEXITCODE" }
$env:LOCALAPPDATA = (New-Item -ItemType Directory "$Work\app data").FullName
& "$Commands\mywc.exe" tools install
if ($LASTEXITCODE -ne 0) { throw "mywc tools install ended with $LASTEXITCODE" }
Push-Location $Work
try { & "$Commands\mywcpp.exe" new hello --vscode } finally { Pop-Location }
if ($LASTEXITCODE -ne 0) { throw "mywcpp new ended with $LASTEXITCODE" }

# Runs test.js in VS Code with this folder and returns the results.
function Invoke-VSCode([string] $Folder, [string] $Kind) {
    $results = "$Work\results$Kind.json"
    $start = New-Object Diagnostics.ProcessStartInfo "$code\Code.exe"
    $start.UseShellExecute = $false
    $start.EnvironmentVariables['MYWC_RESULTS'] = $results
    $start.EnvironmentVariables['MYWC_TOOLCHAIN'] = $Toolchain
    $start.EnvironmentVariables['MYWC_PROJECT'] = $Kind
    $start.Arguments = (@($Folder, "--extensionDevelopmentPath=$PSScriptRoot\vscode", "--extensionTestsPath=$PSScriptRoot\vscode\test.js",
            "--user-data-dir=$data", "--extensions-dir=$extensions") | ForEach-Object { "`"$_`"" }) -join ' '
    $start.Arguments += ' --disable-gpu --disable-workspace-trust --skip-welcome --skip-release-notes'
    $p = [Diagnostics.Process]::Start($start)
    $inTime = $p.WaitForExit(12 * 60 * 1000)
    if (-not $inTime) {
        Get-Process Code -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq "$code\Code.exe" } | Stop-Process -Force
    }

    $all = @()
    if (Test-Path $results) { $all = @([IO.File]::ReadAllText($results) | ConvertFrom-Json | ForEach-Object { $_ }) }
    $finished = $inTime -and $all.Count -and $all[-1].name -eq 'the end'
    $all = @($all | Where-Object { $_.name -ne 'the end' })
    $all += [pscustomobject]@{ name = "VS Code ran all tests: $(Split-Path $Folder -Leaf)"; pass = [bool] $finished; ms = 0; detail = "in time: $inTime" }
    return $all
}

$all = @(Invoke-VSCode $project '') + @(Invoke-VSCode $cmake '1')
# Debugging is over, so nothing of it may still run.
$left = @(Get-Process gdb, mywc, debug, forever, hello, cmake, ninja -ErrorAction SilentlyContinue | Where-Object { $_.Path -and ($_.Path.StartsWith($Work, 'OrdinalIgnoreCase') -or $_.Path.StartsWith($Toolchain, 'OrdinalIgnoreCase')) })
$all += [pscustomobject]@{ name = 'no program is left running'; pass = $left.Count -eq 0; ms = 0; detail = "$($left | ForEach-Object { $_.Name })" }

$failed = 0
$notes = 0
$rows = foreach ($r in $all) {
    $word = if ($r.pass) { 'PASS' } elseif ($Package -and $r.name -like '*IntelliSense*') { $notes++; 'note' } else { $failed++; 'FAIL' }
    $detail = "$($r.detail)" -replace '\s+', ' '
    Write-Host "[$word] $($r.name): $detail ($($r.ms) ms)"
    "| $($r.name) | $(if ($word -eq 'FAIL') { '**FAIL**' } else { $word.ToLowerInvariant() }) | $($detail -replace '\|', '\|') |"
}
if (@($all | Where-Object { -not $_.pass }).Count) {
    Get-ChildItem "$data\logs" -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Length -and ($_.Name -match 'C_C\+\+|cpptools|C-C' -or $_.Name -eq 'exthost.log') } |
        ForEach-Object { Write-Host "`n--- $($_.Name)"; Get-Content $_.FullName -Tail 60 -Encoding UTF8 | Out-Host }
}
$total = "$($all.Count - $failed - $notes) of $($all.Count) tests with VS Code passed$(if ($notes) { ", $notes don't work yet" })"
Write-Host "`n$total"
if ($Summary) {
    [IO.File]::AppendAllText($Summary, (@("### $total", '', '| Test | Result | Detail |', '|---|---|---|') + $rows -join "`n") + "`n")
}
exit [int] ($failed -gt 0)
