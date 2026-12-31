<#
.SYNOPSIS
  Tests mywc on a PC that has other compilers too: MinGW, MSYS2, LLVM and Visual Studio.

.DESCRIPTION
  Finds the other compilers of this PC and puts each of them first on PATH, as if the user had
  installed it before. mywc must still use only its own tools and DLLs. Made for GitHub's PCs,
  which have several compilers. Without any, only one test is left. Downloads CMake and Ninja.
  Exits with 1 if a test fails. Works in Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Install
  The My_W_Compilers folder: the unpacked zip, or the folder of the installer.

.PARAMETER Work
  Gets the test programs.

.PARAMETER Also
  More folders with compilers.

.PARAMETER Summary
  A Markdown file for the results. Default: the summary of the GitHub Actions run, if any.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Install,
    [Parameter(Mandatory = $true)] [string] $Work,
    [string[]] $Also = @(),
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$Install = (Resolve-Path $Install).Path.TrimEnd('\')
$Work = (New-Item -ItemType Directory -Force (Join-Path $Work "neighbours $(Get-Date -Format 'HHmmss')")).FullName
$bin = "$Install\bin"
$tools = "$Install\toolchain\bin"
$oldPath = $env:PATH
$windows = "$env:SystemRoot\System32;$env:SystemRoot"
$env:LOCALAPPDATA = (New-Item -ItemType Directory "$Work\app data").FullName
$env:TMP = $env:TEMP = (New-Item -ItemType Directory "$Work\tmp").FullName
# A leftover of another Python. gdb has a Python of its own.
$env:PYTHONHOME = 'C:\no such python'

$results = New-Object System.Collections.Generic.List[object]
function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    $Detail = ($Detail -replace '\s+', ' ').Trim()
    if ($Detail.Length -gt 900) { $Detail = $Detail.Substring(0, 300) + ' ... ' + $Detail.Substring($Detail.Length - 600) }
    $results.Add([pscustomobject]@{ Test = $Name; Pass = $Pass; Detail = $Detail })
    Write-Host ('[{0}] {1}: {2}' -f $(if ($Pass) { 'PASS' } else { 'FAIL' }), $Name, $Detail)
}

# Quotes one argument the way Windows programs read it.
function ConvertTo-Arg([string] $a) {
    if ($a -ne '' -and $a -notmatch '[\s"]') { return $a }
    return '"' + (($a -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

# Runs a program in $Work and returns its exit code and everything that it wrote. Ends it after
# two minutes.
function Invoke-Program([string] $Exe, [string[]] $Arguments) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo $Exe
    $psi.Arguments = ($Arguments | ForEach-Object { ConvertTo-Arg $_ }) -join ' '
    $psi.WorkingDirectory = $Work
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $psi.RedirectStandardOutput = $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $psi.StandardErrorEncoding = New-Object Text.UTF8Encoding $false
    try { $p = [Diagnostics.Process]::Start($psi) } catch { return [pscustomobject]@{ Exit = -1; Text = "didn't start: $_" } }
    $p.StandardInput.Close()
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(120000)) { & "$env:SystemRoot\System32\taskkill.exe" /f /t /pid $p.Id | Out-Null }
    $p.WaitForExit()
    [pscustomobject]@{ Exit = $p.ExitCode; Text = "$($out.Result) $($err.Result)" }
}

# Passes if the program ends with 0 and writes all of these texts.
function Test-Program([string] $Name, [string] $Exe, [string[]] $Arguments, [string[]] $Has) {
    $r = Invoke-Program $Exe $Arguments
    $missing = @($Has | Where-Object { -not $r.Text.Contains($_) })
    Add-Result $Name ($r.Exit -eq 0 -and $missing.Count -eq 0) "$(if ($missing) { "missing: $($missing -join ' | ') ### " })exit $($r.Exit) $($r.Text)"
}

# --- The other compilers ----------------------------------------------------------
$places = @($Also) + @('C:\mingw64\bin', 'C:\msys64\ucrt64\bin', 'C:\msys64\mingw64\bin', 'C:\msys64\clang64\bin', 'C:\msys64\usr\bin',
    'C:\Strawberry\c\bin', "$env:ProgramFiles\LLVM\bin") + $oldPath.Split(';')
$neighbours = [ordered]@{}
foreach ($folder in $places | Where-Object { $_ -match '^[A-Za-z]:' } | ForEach-Object { $_.TrimEnd('\') }) {
    $has = @('gcc', 'g++', 'clang', 'cl' | Where-Object { [IO.File]::Exists("$folder\$_.exe") })
    if ($has -and $folder -ne $tools -and -not $neighbours.Contains($folder)) { $neighbours[$folder] = @{ PATH = "$folder;$bin;$windows" } }
}
# Visual Studio sets many variables in its own terminal.
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (Test-Path $vswhere) {
    $studio = & $vswhere -latest -products '*' -property installationPath | Select-Object -First 1
    $script = "$studio\VC\Auxiliary\Build\vcvars64.bat"
    if ($studio -and (Test-Path $script)) {
        $env:PATH = "$bin;$windows;$windows\System32\Wbem;$windows\System32\WindowsPowerShell\v1.0"
        [IO.File]::WriteAllText("$Work\studio.cmd", "@call `"$script`" >nul`r`n@set`r`n")
        $set = @{}
        foreach ($line in & "$env:SystemRoot\System32\cmd.exe" /d /c "`"$Work\studio.cmd`"") {
            $name, $value = $line -split '=', 2
            if ($name -and [Environment]::GetEnvironmentVariable($name) -cne $value) { $set[$name] = $value }
        }
        if ($set.Contains('INCLUDE')) { $neighbours["$studio, its terminal"] = $set }
    }
}
Write-Host "Other compilers: $($neighbours.Keys -join '; ')"
Add-Result 'this PC has other compilers' ($neighbours.Count -gt 0 -or -not $env:GITHUB_ACTIONS) ($neighbours.Keys -join '; ')

# --- mywc next to each of them ----------------------------------------------------
$source = @'
#include <windows.h>
#include <iostream>
#include <stdexcept>
int main() {
    char dll[1000] = "none";
    if (HMODULE m = GetModuleHandleA("libstdc++-6.dll")) GetModuleFileNameA(m, dll, sizeof dll);
    try { throw std::runtime_error("caught"); } catch (const std::exception &e) { std::cout << e.what(); }
    std::cout << ", GCC " << __VERSION__ << ", library: " << dll << std::endl;
}
'@
$env:PATH = "$bin;$windows"
$version = (Invoke-Program "$tools\gcc.exe" @('-dumpfullversion')).Text.Trim()
$r = Invoke-Program "$bin\mywc.exe" @('tools', 'install')
Add-Result 'CMake and Ninja' ($r.Exit -eq 0) $r.Text
$r = Invoke-Program "$bin\mywc.exe" @('new', 'app', '--template', 'cpp-console')
if ($r.Exit) { Add-Result 'a new project' $false $r.Text }
$i = 0
foreach ($name in $neighbours.Keys) {
    $i++
    $before = @{}
    foreach ($variable in $neighbours[$name].Keys) {
        $before[$variable] = [Environment]::GetEnvironmentVariable($variable)
        [Environment]::SetEnvironmentVariable($variable, $neighbours[$name][$variable])
    }
    try {
        # A source of its own for each: otherwise the program comes from the cache.
        [IO.File]::WriteAllText("$Work\about$i.cpp", "// $i`n$source")
        New-Item -ItemType Directory "$Work\shared$i" | Out-Null
        Test-Program "${name}: run" "$bin\mywcpp.exe" @('run', "about$i.cpp") @("caught, GCC $version", 'library: none')
        $r = Invoke-Program "$bin\mywcpp.exe" @('-g', '--mywc-dynamic', "about$i.cpp", '-o', "shared$i\about.exe")
        if ($r.Exit) { Add-Result "${name}: build with DLLs" $false $r.Text }
        Test-Program "${name}: our DLLs" "$Work\shared$i\about.exe" @() @("caught, GCC $version", "library: $Work\shared$i\libstdc++-6.dll")
        Test-Program "${name}: gdb" "$bin\mywc.exe" @('gdb', '-nh', '-batch', '-ex', 'python print("Python", 6 * 7)', '-ex', 'break main', '-ex', 'run', '-ex', 'kill', "shared$i\about.exe") @('Python 42', "about$i.cpp:")
        Test-Program "${name}: a project" "$bin\mywc.exe" @('test', '--clean', '--project', 'app') @('100% tests passed')
        # Every tool that CMake has found: compiler, linker, ar and the others.
        $cache = "$Work\app\out\mywc\debug\CMakeCache.txt"
        $used = @(if (Test-Path $cache) { [regex]::Matches([IO.File]::ReadAllText($cache), '(?m)^(CMAKE_\w+):\w+=(\S.*\.exe)\s*$') | ForEach-Object { $_.Groups[2].Value.Replace('/', '\') } })
        $foreign = @($used | Where-Object { -not $_.StartsWith("$Install\", 'OrdinalIgnoreCase') -and -not $_.StartsWith("$env:LOCALAPPDATA\", 'OrdinalIgnoreCase') })
        Add-Result "${name}: the project's tools are ours" ($used.Count -gt 8 -and $foreign.Count -eq 0) "$($used.Count) tools; others: $($foreign -join ', ')"
        # doctor names other GCCs, and which commands start them.
        $first = $env:PATH.Split(';')[0].TrimEnd('\')
        if ([IO.File]::Exists("$first\gcc.exe")) {
            $env:PATH = "$first;$tools;$bin;$windows"
            $r = Invoke-Program "$bin\mywc.exe" @('doctor')
            Add-Result "${name}: doctor" ($r.Text.Contains('Other GCCs are on PATH') -and $r.Text.Contains("gcc: $first")) $r.Text
        }
    } catch { Add-Result "${name}: the test itself" $false "$_ $($_.ScriptStackTrace)" } finally {
        foreach ($variable in $before.Keys) {
            # $null would make an empty variable in PowerShell 7.5 and newer.
            $value = if ($null -eq $before[$variable]) { [NullString]::Value } else { $before[$variable] }
            [Environment]::SetEnvironmentVariable($variable, $value)
        }
    }
}

$failed = @($results | Where-Object { -not $_.Pass })
$total = "$($results.Count - $failed.Count) of $($results.Count) tests next to other compilers passed"
Write-Host "`n$total"
if ($Summary) {
    $lines = @("### $total", '', '| Test | | Details |', '|---|---|---|')
    $lines += $results | ForEach-Object { "| $($_.Test) | $(if ($_.Pass) { 'pass' } else { '**FAIL**' }) | $($_.Detail -replace '\|', '\|') |" }
    [IO.File]::AppendAllLines($Summary, [string[]] $lines)
}
exit [int]($failed.Count -gt 0)
