<#
.SYNOPSIS
  Tests the installer, "mywc update" and the zip's install.ps1: install, upgrade, uninstall
  and PATH.

.DESCRIPTION
  Made for CI and for a PC that is there only for tests (test-release.ps1): it installs My_W_Compilers for the current user, changes the user's PATH, and
  puts both back at the end. It stops if My_W_Compilers is installed already. Only
  "mywc update" opens a window, which shows its progress. Exits with 1 if a test fails. Works in Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Setup
  My_W_Compilers-<version>-x64-setup.exe.

.PARAMETER Folder
  The My_W_Compilers folder from the zip of the same build.

.PARAMETER Work
  Gets the log files of the installer, and a copy of the uninstaller.

.PARAMETER Summary
  A Markdown file for the results. Default: the summary of the GitHub Actions run, if any.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Setup,
    [Parameter(Mandatory = $true)] [string] $Folder,
    [Parameter(Mandatory = $true)] [string] $Work,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$Setup = (Resolve-Path $Setup).Path
$Folder = (Resolve-Path $Folder).Path.TrimEnd('\')
$Work = (New-Item -ItemType Directory -Force $Work).FullName
$installed = "$env:LOCALAPPDATA\Programs\My_W_Compilers"
$kept = "$env:LOCALAPPDATA\My_W_Compilers"
$entry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{9E434CEA-F9F4-418B-A370-6D06F7F9900D}_is1'
if ((Test-Path $entry) -or (Test-Path $installed)) { throw 'My_W_Compilers is installed on this PC, so this test would change it.' }

$results = New-Object System.Collections.Generic.List[object]
function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    $Detail = ($Detail -replace '\s+', ' ').Trim()
    if ($Detail.Length -gt 500) { $Detail = $Detail.Substring(0, 500) + '...' }
    $results.Add([pscustomobject]@{ Test = $Name; Pass = $Pass; Detail = $Detail })
    Write-Host ('[{0}] {1}: {2}' -f $(if ($Pass) { 'PASS' } else { 'FAIL' }), $Name, $Detail)
}

# The user's PATH as it is stored, with its type.
$environment = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
function Get-UserPath {
    if ($environment.GetValueNames() -notcontains 'Path') { return '(none)' }
    "$($environment.GetValueKind('Path')): $($environment.GetValue('Path', '', 'DoNotExpandEnvironmentNames'))"
}
function Set-UserPath([string] $Text, [string] $Kind) {
    if ($Text) { $environment.SetValue('Path', $Text, $Kind) } else { $environment.DeleteValue('Path', $false) }
}
function Test-UserPath([string] $Name, [string] $Expected) {
    $now = Get-UserPath
    Add-Result $Name ($now -ceq $Expected) "$now$(if ($now -cne $Expected) { "; expected $Expected" })"
}

# Runs a command in cmd with the PATH that a new terminal gets. Only Windows' own folders and
# the user's PATH, because GitHub's PCs have other compilers.
function Invoke-NewTerminal([string] $Command, [string] $System = "$env:SystemRoot\System32;$env:SystemRoot") {
    $old = $env:PATH
    $env:PATH = "$System;$([Environment]::GetEnvironmentVariable('Path', 'User'))"
    $ErrorActionPreference = 'Continue'
    try { "$(& "$env:SystemRoot\System32\cmd.exe" /d /c "$Command 2>&1")" } finally { $env:PATH = $old }
}

# Which of these commands the PATH of the whole PC has already, as "gcc: folder".
function Get-Others {
    $folders = [Environment]::GetEnvironmentVariable('Path', 'Machine').Split(';') | Where-Object { $_ -match '^([A-Za-z]:|\\\\)' } | ForEach-Object { $_.TrimEnd('\') }
    @(foreach ($name in 'gcc', 'g++', 'gdb', 'make') {
            $folders | Where-Object { [IO.File]::Exists("$_\$name.exe") } | Select-Object -First 1 | ForEach-Object { "${name}: $_" }
        })
}

# Runs the installer or the uninstaller without a window and returns its exit code. -Wait
# also waits for the copy of itself that the uninstaller starts.
function Invoke-Setup([string] $Program, [string] $Log, [string[]] $Options = @()) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $all = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$Work\$Log`"") + $Options
    $p = Start-Process $Program -ArgumentList $all -Wait -PassThru
    [pscustomobject]@{ Exit = $p.ExitCode; Text = "exit $($p.ExitCode), $([int] $clock.Elapsed.TotalSeconds) s" }
}

function Get-Files([string] $Root) {
    $files = @{}
    Get-ChildItem $Root -Recurse -File -Force | ForEach-Object { $files[$_.FullName.Substring($Root.Length + 1)] = $_ }
    $files
}

$server = $null
$before = Get-UserPath
$beforeText = $environment.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
$beforeKind = if ($before -ne '(none)') { [string] $environment.GetValueKind('Path') } else { 'String' }
try {
    # --- install.ps1 ----------------------------------------------------------
    # With things that must stay: a %NAME%, an empty entry and a \ at the end.
    $own = '%USERPROFILE%\my tools;C:\other\;;C:\last one\'
    $bin = "$Folder\bin"
    $tools = "$Folder\toolchain\bin"
    $others = @(Get-Others)
    # A clean Windows has no PowerShell 7.
    foreach ($shell in 'powershell', 'pwsh' | Where-Object { Get-Command $_ -ErrorAction SilentlyContinue }) {
        $run = { & $shell -NoProfile -ExecutionPolicy Bypass -File "$Folder\install.ps1" @args | Out-Null; if ($LASTEXITCODE) { throw "install.ps1 ended with $LASTEXITCODE" } }
        Set-UserPath $own 'ExpandString'
        & $run
        Test-UserPath "install.ps1 in ${shell}" "ExpandString: $bin;$own"
        $left = @([Environment]::GetEnvironmentVariables('User').Keys | Where-Object { $_ -like 'MYWC*' })
        Add-Result "install.ps1 in ${shell}: no other variables" ($left.Count -eq 0) ($left -join ', ')
        & $run -Gcc
        & $run -Gcc
        Test-UserPath "install.ps1 -Gcc, twice" "ExpandString: $tools;$bin;$own"
        & $run
        Test-UserPath 'install.ps1 without -Gcc again' "ExpandString: $bin;$own"
        & $run -Remove
        Test-UserPath 'install.ps1 -Remove' "ExpandString: $own"
        # Windows searches the PATH of the whole PC first, so these commands stay with others.
        $text = "$(& $shell -NoProfile -ExecutionPolicy Bypass -File "$Folder\install.ps1" -Gcc)"
        $missing = @($others | Where-Object { -not $text.Contains($_) })
        Add-Result 'install.ps1 -Gcc: other programs with these names' ($missing.Count -eq 0 -and $text.Contains('still start other programs') -eq ($others.Count -gt 0)) "$text; missing: $($missing -join ', ')"
        & $run -Remove
    }
    Set-UserPath '' ''
    & $run
    Test-UserPath 'install.ps1 without a PATH' "String: $bin"
    $text = Invoke-NewTerminal 'mywc doctor'
    Add-Result 'a new terminal knows mywc' ($text.Contains('mywc is on PATH')) $text
    & $run -Remove
    Test-UserPath 'and nothing stays behind' '(none)'
    $text = Invoke-NewTerminal "`"$bin\mywc.exe`" doctor"
    Add-Result 'doctor shows how to run install.ps1' ($text.Contains("powershell -ExecutionPolicy Bypass -File `"$Folder\install.ps1`"")) $text

    # --- Install --------------------------------------------------------------
    Set-UserPath $own 'ExpandString'
    $bin = "$installed\bin"
    $tools = "$installed\toolchain\bin"
    $r = Invoke-Setup $Setup 'install.log'
    Add-Result 'install' ($r.Exit -eq 0 -and (Test-Path "$bin\mywc.exe")) $r.Text
    if ($r.Exit -ne 0) { throw 'the installer failed' }
    $ready = "$(Get-Content "$Work\install.log" | Where-Object { $_.Contains('Ready to Install shows: ') })"
    Add-Result 'the page "Ready to Install" has short texts only' ($ready.EndsWith('Once a day, ask GitHub whether there is a new version')) $ready

    $zip = Get-Files $Folder
    $here = Get-Files $installed
    $wrong = @($zip.Keys | Where-Object { $_ -ne 'install.ps1' } | Where-Object {
            -not $here.ContainsKey($_) -or (Get-FileHash $zip[$_].FullName).Hash -ne (Get-FileHash $here[$_].FullName).Hash })
    $more = @($here.Keys | Where-Object { -not $zip.ContainsKey($_) } | Sort-Object) -join ' '
    Add-Result 'the same files as in the zip' ($zip.Count -gt 1000 -and -not $wrong -and $more -eq 'share\installed-files.txt unins000.dat unins000.exe') `
        "$($zip.Count) in the zip; missing or different: $($wrong.Count) $($wrong | Select-Object -First 5); more: $more"
    $list = @(Get-Content "$installed\share\installed-files.txt")
    Add-Result 'the list of files' ($list.Count -eq $zip.Count - 1 -and -not (Compare-Object $list @($zip.Keys | Where-Object { $_ -ne 'install.ps1' }))) "$($list.Count) lines"
    Test-UserPath 'PATH: mywc, and everything else as before' "ExpandString: $bin;$own"

    $version = (Get-Item $Setup).Name -replace '^My_W_Compilers-(.+)-x64-setup\.exe$', '$1'
    $app = Get-ItemProperty $entry
    $shown = "$($app.DisplayName) | $($app.DisplayVersion) | $($app.Publisher) | $($app.InstallLocation) | $($app.EstimatedSize) KB"
    Add-Result 'Installed apps in Windows'' settings' ($shown.StartsWith("My_W_Compilers | $version | Onwcan (Onur Can Urhan) | $installed\ | ")) $shown

    Copy-Item "$PSScriptRoot\src\hello.c" $Work
    $text = Invoke-NewTerminal "mywc run `"$Work\hello.c`""
    Add-Result 'a new terminal builds and runs a program' ($text.Contains('hello from C') -and (Test-Path $kept)) $text
    $text = Invoke-NewTerminal 'where gcc make'
    Add-Result 'gcc is not on PATH' (-not $text.Contains($installed)) $text

    # --- Upgrade --------------------------------------------------------------
    # As if the installed version had a file more. The user's own files in there must stay.
    $old = 'toolchain\lib\old version\old file.txt'
    New-Item -ItemType Directory (Split-Path "$installed\$old") | Out-Null
    [IO.File]::WriteAllText("$installed\$old", 'old')
    [IO.File]::AppendAllText("$installed\share\installed-files.txt", "$old`r`n")
    [IO.File]::WriteAllText("$installed\toolchain\include\my own.h", 'mine')
    [IO.File]::WriteAllText("$installed\README.txt", 'old text')
    $r = Invoke-Setup $Setup 'upgrade.log' '/TASKS=gcc'
    $here = Get-Files $installed
    Add-Result 'upgrade' ($r.Exit -eq 0 -and $here.Count -eq $zip.Count + 3 -and $here.ContainsKey('toolchain\include\my own.h') -and
        (Get-FileHash "$installed\README.txt").Hash -eq (Get-FileHash "$Folder\README.txt").Hash) "$($r.Text); $($here.Count) files"
    Add-Result 'upgrade: old files are gone' (-not (Test-Path (Split-Path "$installed\$old")) -and (Test-Path "$installed\toolchain\lib")) $old
    Test-UserPath 'PATH: gcc too' "ExpandString: $tools;$bin;$own"
    $off = "$kept\update-check-off"
    Add-Result 'the checkbox for new versions, not ticked' (Test-Path $off) $off
    $text = Invoke-NewTerminal 'gcc -dumpversion && make --version && g++ -dumpmachine'
    Add-Result 'a new terminal knows gcc, g++ and make' ($text -match '^\d+\.\d+\.\d+ GNU Make' -and $text.Contains('x86_64-w64-mingw32')) $text
    # What the installer would show, and what doctor says in a real new terminal.
    $line = "$(Get-Content "$Work\upgrade.log" | Where-Object { $_.Contains('Commands of others on the PATH') })"
    $missing = @($others | Where-Object { -not ($line -replace ':  ', ': ').Contains($_) })
    Add-Result 'the installer knows other programs with these names' ($line -and $missing.Count -eq 0) "$line; missing: $($missing -join ', ')"
    $text = Invoke-NewTerminal 'mywc doctor'
    Add-Result 'doctor: gcc is on PATH' ($text.Contains('gcc, g++, gdb and make are on PATH too')) $text
    if ($others) {
        $text = Invoke-NewTerminal 'mywc doctor' ([Environment]::GetEnvironmentVariable('Path', 'Machine'))
        $missing = @($others | Where-Object { -not $text.Contains($_) })
        Add-Result 'doctor: the PATH of the whole PC comes first' ($text.Contains('These commands start other programs') -and $missing.Count -eq 0) "missing: $($missing -join ', ') ### $text"
    }
    $r = Invoke-Setup $Setup 'again.log'
    Test-UserPath 'installing again keeps the choice' "ExpandString: $tools;$bin;$own"

    # --- mywc update ----------------------------------------------------------
    # With a server on this PC in GitHub's place. The "new" version is this installer again.
    $fake = (New-Item -ItemType Directory "$Work\fake GitHub").FullName
    Copy-Item $Setup "$fake\setup.exe"
    $list = '[{"tag_name":"v99.0.0","draft":false,"prerelease":false,"assets":[{"name":"My_W_Compilers-99.0.0-x64-setup.exe","digest":"sha256:HASH"}]}]'
    [IO.File]::WriteAllText("$fake\releases.json", $list.Replace('HASH', '0' * 64))
    $server = Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\update-server.ps1`" -Folder `"$fake`"" -WindowStyle Hidden -PassThru
    for ($i = 0; -not (Test-Path "$fake\port.txt") -and $i -lt 300; $i++) { Start-Sleep -Milliseconds 100 }
    $env:MYWC_TEST_SERVER = [IO.File]::ReadAllText("$fake\port.txt")
    [IO.File]::WriteAllText("$installed\README.txt", 'old text')
    $new = "$kept\update\My_W_Compilers-99.0.0-x64-setup.exe"
    $text = Invoke-NewTerminal 'mywc update'
    Add-Result 'update: refuses a wrong file' ($text.Contains('SHA-256') -and -not (Test-Path $new) -and [IO.File]::ReadAllText("$installed\README.txt") -eq 'old text') $text

    [IO.File]::WriteAllText("$fake\releases.json", $list.Replace('HASH', (Get-FileHash $Setup).Hash.ToLower()))
    # A program under "mywc run" that waits for input: the installer must not touch anything.
    Copy-Item "$PSScriptRoot\src\args.c" $Work
    $info = New-Object Diagnostics.ProcessStartInfo "$bin\mywc.exe", "run `"$Work\args.c`""
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $busy = [Diagnostics.Process]::Start($info)
    for ($i = 0; -not (Get-Process args -ErrorAction SilentlyContinue) -and $i -lt 300; $i++) { Start-Sleep -Milliseconds 100 }
    $r = Invoke-Setup $Setup 'busy.log'
    $alive = -not $busy.HasExited
    $busy.StandardInput.WriteLine('go on')
    $busy.StandardInput.Close()
    $busy.WaitForExit()
    Add-Result 'the installer waits for a running mywc' ($r.Exit -ne 0 -and $alive -and $busy.ExitCode -eq 42 -and [IO.File]::ReadAllText("$installed\README.txt") -eq 'old text') "$($r.Text); alive: $alive, then exit $($busy.ExitCode)"

    $clock = [Diagnostics.Stopwatch]::StartNew()
    $text = Invoke-NewTerminal 'mywc update'
    $told = [int] $clock.Elapsed.TotalSeconds
    $mark = "$(Get-Content $new -Stream Zone.Identifier -ErrorAction SilentlyContinue)"
    $log = "$kept\update\setup.log"
    $setups = { @(Get-Process 'My_W_Compilers-99.0.0-x64-setup*' -ErrorAction SilentlyContinue) }
    while ((& $setups) -and $clock.Elapsed.TotalSeconds -lt 180) { Start-Sleep -Milliseconds 200 }
    & $setups | Stop-Process -Force
    $end = @(Get-Content $log -ErrorAction SilentlyContinue | Where-Object { $_ -match 'Installation process succeeded|Setup exit code|Message box' }) -join ' '
    Copy-Item $log "$Work\update.log" -ErrorAction SilentlyContinue
    Add-Result 'update' ($text.Contains('runs in its own window now') -and $end -match 'succeeded' -and $end -notmatch 'Message box' -and
        (Get-FileHash "$installed\README.txt").Hash -eq (Get-FileHash "$Folder\README.txt").Hash) "$text; told after $told s, done after $([int] $clock.Elapsed.TotalSeconds) s: $end"
    Add-Result 'update: marked as a download' ($mark.Contains('ZoneId=3')) $mark
    Test-UserPath 'update: PATH stays' "ExpandString: $tools;$bin;$own"
    Add-Result 'update: the choice about new versions stays' (Test-Path $off) $off
    Remove-Item Env:MYWC_TEST_SERVER
    $r = Invoke-Setup $Setup 'updates.log' '/TASKS=updates'
    Add-Result 'the checkbox for new versions, ticked' ($r.Exit -eq 0 -and -not (Test-Path $off) -and (Test-Path "$kept\update-check")) $r.Text
    Test-UserPath 'PATH: gcc not ticked any more' "ExpandString: $bin;$own"
    # With entries that Windows accepts but that look different, and gcc is on PATH until the end.
    Set-UserPath "$($bin.ToUpperInvariant())\;$own" 'ExpandString'
    $r = Invoke-Setup $Setup 'gcc.log' '/TASKS=gcc,updates'
    Test-UserPath 'PATH: gcc ticked again' "ExpandString: $tools;$($bin.ToUpperInvariant())\;$own"

    # --- Uninstall ------------------------------------------------------------
    # For packaging\list-files.ps1: this file exists only where the installer has run.
    Copy-Item "$installed\unins000.exe" $Work
    Remove-Item "$installed\toolchain\include\my own.h"
    $r = Invoke-Setup "$installed\unins000.exe" 'uninstall.log'
    for ($i = 0; (Test-Path $installed) -and $i -lt 100; $i++) { Start-Sleep -Milliseconds 100 }
    $left = if (Test-Path $installed) { @((Get-Files $installed).Keys) -join ' ' } else { 'nothing' }
    Add-Result 'uninstall' ($r.Exit -eq 0 -and -not (Test-Path $installed)) "$($r.Text), left: $left"
    Test-UserPath 'PATH is as before' "ExpandString: $own"
    Add-Result 'nothing else stays behind' (-not (Test-Path $entry) -and -not (Test-Path $kept)) "$entry, $kept"
} catch {
    Add-Result 'the test itself' $false "$_ $($_.ScriptStackTrace)"
} finally {
    if ($server -and -not $server.HasExited) { $server.Kill() }
    Remove-Item Env:MYWC_TEST_SERVER -ErrorAction SilentlyContinue
    if (Test-Path "$installed\unins000.exe") { $null = Invoke-Setup "$installed\unins000.exe" 'cleanup.log' }
    Set-UserPath $beforeText $beforeKind
}
Test-UserPath 'the PATH of this PC is back' $before
$environment.Close()

$failed = @($results | Where-Object { -not $_.Pass })
if ($failed) {
    Get-ChildItem "$Work\*.log" | ForEach-Object {
        Write-Host "`n--- $($_.Name)"
        # Not the thousands of lines about single files.
        Get-Content $_.FullName | Where-Object { $_ -match 'error|fail|warn|exception|PATH|older version|Exit code|denied' } | Select-Object -Last 40 | Out-Host
    }
}
$total = "$($results.Count - $failed.Count) of $($results.Count) tests of the installer passed"
Write-Host "`n$total"
if ($Summary) {
    $lines = @("### $total", '', '| Test | | Details |', '|---|---|---|')
    $lines += $results | ForEach-Object { "| $($_.Test) | $(if ($_.Pass) { 'pass' } else { '**FAIL**' }) | $($_.Detail -replace '\|', '\|') |" }
    [IO.File]::AppendAllLines($Summary, [string[]] $lines)
}
exit [int]($failed.Count -gt 0)
