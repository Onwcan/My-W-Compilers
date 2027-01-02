<#
.SYNOPSIS
  Tests the kinds of programs that people build for Windows, and the debugger.

.DESCRIPTION
  Three parts, with the sources in programs\:
  - C and C++ together: a DLL in C++ with a program in C and one in C++.
  - Programs for Windows: with a window, icon, version and manifest, with a static library, and
    with DLLs in every usual way. A table says which DLLs each of them needs.
  - gdb: breakpoints, variables, threads, DLLs, input, Ctrl+C, and that nothing stays behind.
  No window appears. Works in Windows PowerShell 5.1 and PowerShell 7. Exits with 1 if a test fails.

.PARAMETER Install
  The My_W_Compilers folder.

.PARAMETER PackageFamily
  Only for the Store package, as in run-tests.ps1: its commands are in another folder.

.EXAMPLE
  .\test-programs.ps1 -Install C:\t\My_W_Compilers -Work C:\t\work
#>
param(
    [Parameter(Mandatory = $true)] [string] $Install,
    [Parameter(Mandatory = $true)] [string] $Work,
    [string] $PackageFamily,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$Install = (Resolve-Path $Install).Path.TrimEnd('\')
New-Item -ItemType Directory -Force $Work | Out-Null
$Work = (New-Item -ItemType Directory (Join-Path (Resolve-Path $Work).Path ('programs ' + (Get-Date -Format 'HHmmss')))).FullName
Copy-Item "$PSScriptRoot\programs\*", "$PSScriptRoot\compat\check.h", "$PSScriptRoot\src\crash.c" $Work
$bin = if ($PackageFamily) { "$env:LOCALAPPDATA\Microsoft\WindowsApps" } else { "$Install\bin" }
$mywc = "$bin\mywc.exe"
$mywcpp = "$bin\mywcpp.exe"
# Only mywc and Windows on PATH: no runtime DLLs of a compiler.
$env:PATH = "$bin;$env:SystemRoot\System32;$env:SystemRoot"
$env:TMP = $env:TEMP = (New-Item -ItemType Directory "$Work\tmp").FullName
$env:LOCALAPPDATA = (New-Item -ItemType Directory "$Work\app data").FullName
foreach ($name in 'CPATH', 'C_INCLUDE_PATH', 'CPLUS_INCLUDE_PATH', 'LIBRARY_PATH', 'COMPILER_PATH', 'GCC_EXEC_PREFIX') {
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
}

# When the console uses UTF-8, Windows PowerShell sends every program a byte order mark first.
if ([Console]::InputEncoding.GetPreamble()) { [Console]::InputEncoding = New-Object Text.UTF8Encoding $false }

$results = New-Object System.Collections.Generic.List[object]
function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    $Detail = ($Detail -replace '\x1b\[[0-9;]*[mK]' -replace '\s+', ' ').Trim()
    $most = if ($Pass) { 300 } else { 5000 }
    if ($Detail.Length -gt $most) { $Detail = $Detail.Substring(0, $most) + '...' }
    $results.Add([pscustomobject]@{ Test = $Name; Pass = $Pass; Detail = $Detail })
    Write-Host ('[{0}] {1}: {2}' -f $(if ($Pass) { 'PASS' } else { 'FAIL' }), $Name, $Detail)
}

function ConvertTo-Arg([string] $a) {
    if ($a -ne '' -and $a -notmatch '[\s"]') { return $a }
    '"' + (($a -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}
function Start-Proc([string] $Exe, [string[]] $Arguments, [string] $InputText = '') {
    $info = New-Object Diagnostics.ProcessStartInfo $Exe, (($Arguments | ForEach-Object { ConvertTo-Arg $_ }) -join ' ')
    $info.WorkingDirectory = $Work
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $info.StandardErrorEncoding = New-Object Text.UTF8Encoding $false
    $run = @{ Process = $null; Out = $null; Err = $null; Problem = '' }
    try { $run.Process = [Diagnostics.Process]::Start($info) } catch { $run.Problem = "didn't start: $($_.Exception.InnerException.Message)"; return $run }
    $run.Out = $run.Process.StandardOutput.ReadToEndAsync()
    $run.Err = $run.Process.StandardError.ReadToEndAsync()
    $run.Process.StandardInput.Write($InputText)
    $run.Process.StandardInput.Close()
    $run
}
function Wait-Proc($Run) {
    if (-not $Run.Process) { return [pscustomobject]@{ Exit = -1; Out = ''; Err = $Run.Problem } }
    if (-not $Run.Process.WaitForExit(120000)) { $Run.Process.Kill(); return [pscustomobject]@{ Exit = -1; Out = ''; Err = 'took more than 2 minutes' } }
    [pscustomobject]@{ Exit = $Run.Process.ExitCode; Out = $Run.Out.Result.Replace("`r`n", "`n"); Err = $Run.Err.Result.Replace("`r`n", "`n") }
}
function Invoke-Proc([string] $Exe, [string[]] $Arguments = @(), [string] $InputText = '') { Wait-Proc (Start-Proc $Exe $Arguments $InputText) }
function Format-Run($r) { 'exit {0} (0x{0:X8}): {1} {2}' -f $r.Exit, $r.Out, $r.Err }

# Runs the compiler. It may say only which DLLs it copied.
function Test-Build([string] $Name, [string] $Compiler, [string[]] $Arguments) {
    $r = Invoke-Proc $Compiler $Arguments
    $said = @($r.Err.Split("`n") | Where-Object { $_ -and $_ -notlike 'mywc: copied *' })
    if ($r.Exit -eq 0 -and -not $r.Out -and -not $said) { return $true }
    Add-Result "build: $Name" $false (Format-Run $r)
    $false
}
# A program that prints "ok:" or "FAILED:" for each of its checks (compat\check.h).
function Test-Checks([string] $Name, $r, [string] $Text = $r.Out) {
    $good = @([regex]::Matches($Text, '(?m)^ok: (.+)$') | ForEach-Object { $_.Groups[1].Value })
    $pass = $r.Exit -eq 0 -and $good.Count -gt 0 -and $Text -notmatch 'FAILED' -and -not $r.Err
    Add-Result $Name $pass $(if ($pass) { $good -join '; ' } else { "$(Format-Run $r) $Text" })
}
function Test-Output([string] $Name, $r, [string] $Expected) {
    $pass = $r.Exit -eq 0 -and $r.Out -eq $Expected -and -not $r.Err
    Add-Result $Name $pass $(if ($pass) { $r.Out } else { Format-Run $r })
}

# What a program needs: the DLLs of Windows, and the files that have to be next to it.
$needs = New-Object System.Collections.Generic.List[string]
function Add-Needs([string] $What, [string] $File) {
    $folder = Split-Path "$Work\$File"
    $windows = @(); $beside = @(); $missing = @(); $open = @("$Work\$File")
    while ($open) {
        $next = @()
        foreach ($one in $open) {
            $r = Invoke-Proc $mywc @('objdump', '-p', $one)
            foreach ($dll in [regex]::Matches($r.Out, 'DLL Name:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() }) {
                if (Test-Path "$folder\$dll") { if ($beside -notcontains $dll) { $beside += $dll; $next += "$folder\$dll" } }
                elseif ($dll -like 'api-ms-win-crt-*') { $windows += 'ucrtbase.dll' } # its official names
                elseif (Test-Path "$env:SystemRoot\System32\$dll") { $windows += $dll }
                else { $missing += $dll }
            }
        }
        $open = $next
    }
    $windows = @($windows | Sort-Object -Unique)
    Add-Result "what it needs: $What" ($windows.Count -gt 0 -and -not $missing) "Windows: $($windows -join ', '); next to it: $($beside -join ', '); missing: $($missing -join ', ')"
    $needs.Add("| $What | $($windows -join ', ') | $(if ($beside) { ($beside | Sort-Object) -join ', ' } else { 'nothing' }) |")
}

# --- C and C++ together -------------------------------------------------------
$warnings = '-Wall', '-Wextra', '-O2'
$null = Test-Build 'a DLL in C++' $mywcpp ($warnings + @('-shared', 'parts.cpp', '-o', 'parts.dll', '-Wl,--out-implib,libparts.dll.a'))
$copied = @(Get-ChildItem $Work -Filter 'lib*.dll' | ForEach-Object { $_.Name } | Sort-Object)
Add-Result 'a DLL in C++ gets its runtime' (($copied -join ' ') -eq 'libatomic-1.dll libgcc_s_seh-1.dll libstdc++-6.dll libwinpthread-1.dll') ($copied -join ', ')
if (Test-Build 'a program in C with a DLL in C++' $mywc ($warnings + @('c-with-cpp.c', '-L.', '-lparts', '-o', 'c-with-cpp'))) {
    Test-Checks 'a program in C with a DLL in C++' (Invoke-Proc "$Work\c-with-cpp.exe")
    Add-Needs 'C with a DLL in C++' 'c-with-cpp.exe'
}
if (Test-Build 'a program in C++ with a DLL in C++' $mywcpp ($warnings + @('--mywc-dynamic', 'cpp-with-cpp.cpp', '-L.', '-lparts', '-o', 'cpp-with-cpp'))) {
    Test-Checks 'a program in C++ with a DLL in C++ (--mywc-dynamic)' (Invoke-Proc "$Work\cpp-with-cpp.exe")
    Add-Needs 'C++ with a DLL in C++' 'cpp-with-cpp.exe'
}
# Without --mywc-dynamic, program and DLL have a C++ library each. Everything works except a 16-byte
# atomic variable that both change: each library has its own locks for it. The README says so.
if (Test-Build 'the same program without --mywc-dynamic' $mywcpp ($warnings + @('cpp-with-cpp.cpp', '-L.', '-lparts', '-o', 'cpp-mixed'))) {
    $r = Invoke-Proc "$Work\cpp-mixed.exe"
    $good = [regex]::Matches($r.Out, '(?m)^ok: (?!one atomic variable)').Count
    $bad = @($r.Out.Split("`n") | Where-Object { $_ -match '^FAILED' -and $_ -notmatch ': one atomic variable of 16 bytes$' })
    Add-Result 'the same program without --mywc-dynamic: all but the atomic variable' ($good -eq 12 -and -not $bad -and -not $r.Err) $(Format-Run $r)
}

# --- Programs for Windows -----------------------------------------------------
# An icon of one color with 16 x 16 points: blue, green, red, opaque.
$image = [BitConverter]::GetBytes(40) + [BitConverter]::GetBytes(16) + [BitConverter]::GetBytes(32) + [byte[]] (1, 0, 32, 0) + (New-Object byte[] 24)
$image += @(1..256 | ForEach-Object { 255, 128, 0, 255 }) + (New-Object byte[] 64)
$header = [byte[]] (0, 0, 1, 0, 1, 0, 16, 16, 0, 0, 1, 0, 32, 0) + [BitConverter]::GetBytes($image.Count) + [BitConverter]::GetBytes(22)
[IO.File]::WriteAllBytes("$Work\window.ico", [byte[]] ($header + $image))
if (Test-Build 'a window' $mywc @('-Wall', '-Wextra', 'window.c', 'window.rc', '-mwindows', '-lversion', '-lcomctl32', '-o', 'window')) {
    $r = Invoke-Proc "$Work\window.exe" @('one', 'two')
    Test-Checks 'a window with an icon, a version and a manifest' $r $(if (Test-Path "$Work\window.txt") { [IO.File]::ReadAllText("$Work\window.txt").Replace("`r`n", "`n") } else { 'no window.txt' })
    Add-Needs 'window, icon, version, manifest' 'window.exe'
}
$wide = "$([char]0x11F)$([char]0x6D4B)$([char]0xD83D)$([char]0xDE00)"
if (Test-Build 'wmain' $mywc @('-Wall', '-Wextra', '-municode', 'wide.c', '-o', 'wide')) {
    Test-Checks 'wmain (-municode)' (Invoke-Proc "$Work\wide.exe" @('two words', $wide))
    Add-Needs 'console' 'wide.exe'
}

# One small library in every usual way. The DLL starts to count at 100.
New-Item -ItemType Directory "$Work\static", "$Work\dll" | Out-Null
$built = (Test-Build 'an object file' $mywc @('-c', '-O2', 'count.c', '-o', 'static\count.o')) -and
    (Test-Build 'a static library' $mywc @('ar', 'rcs', 'static\libcount.a', 'static\count.o')) -and
    (Test-Build 'a program with a static library' $mywc @('use-count.c', '-Lstatic', '-lcount', '-o', 'static\use'))
if ($built) {
    Test-Output 'a static library' (Invoke-Proc "$Work\static\use.exe") "1 6`n"
    Add-Needs 'static library' 'static\use.exe'
}
if (Test-Build 'a DLL with an import library' $mywc @('-shared', '-DBUILDS_COUNT', 'count.c', '-o', 'dll\count.dll', '-Wl,--out-implib,dll\libcount.dll.a')) {
    # An import library for a DLL that came without one: from the list of what it offers.
    $r = Invoke-Proc $mywc @('gendef', '-', 'dll\count.dll')
    [IO.File]::WriteAllText("$Work\dll\count.def", $r.Out)
    $null = Test-Build 'an import library from a .def file' $mywc @('dlltool', '-d', 'dll\count.def', '-D', 'count.dll', '-l', 'dll\libfromdef.a')
    Copy-Item "$Work\dll\libcount.dll.a" "$Work\dll\other.lib" # the name that Visual Studio would use
    foreach ($way in @('its import library', @('-Ldll', '-lcount')), @('a .lib file', @('-L', 'dll', '-l', 'other')),
        @('an import library from a .def file', @('-Ldll', '-lfromdef')), @('the DLL itself', @('dll\count.dll')), @('both static and DLL there', @('-Ldll', '-Lstatic', '-lcount'))) {
        $own = @(if ($way[0] -notlike 'both*') { '-DUSES_COUNT_DLL' }) # the static one wins
        if (Test-Build "a DLL by $($way[0])" $mywc ($own + @('use-count.c') + $way[1] + @('-o', 'dll\use'))) {
            Test-Output "a DLL by $($way[0])" (Invoke-Proc "$Work\dll\use.exe") $(if ($own) { "101 106`n" } else { "1 6`n" })
            if ($way[0] -eq 'its import library') { Add-Needs 'DLL with import library' 'dll\use.exe' }
        }
    }
    # Windows' own DLLs in a folder of the user don't replace our libraries.
    $r = Invoke-Proc $mywc @('-###', 'window.c', "-L$env:SystemRoot\System32", '-lcomctl32', '-o', 'x')
    Add-Result 'a folder with DLLs that we have libraries for' ($r.Exit -eq 0 -and $r.Err.Contains('-lcomctl32') -and -not $r.Err.Contains('-l:')) $(if ($r.Exit) { Format-Run $r })
    if (Test-Build 'LoadLibrary' $mywc @('-Wall', '-Wextra', 'load-count.c', '-o', 'dll\load')) {
        Test-Output 'a DLL by LoadLibrary' (Invoke-Proc "$Work\dll\load.exe") "107`n107`n"
        Add-Needs 'DLL loaded while the program runs (count.dll too)' 'dll\load.exe'
    }
}

# --- The debugger -------------------------------------------------------------
function Get-Gdb([string[]] $Commands, [string[]] $Program) { @('gdb', '-nh', '-batch') + @($Commands | ForEach-Object { '-ex', $_ }) + $Program }
# One row for each part of a session. The first one that fails shows everything gdb said.
function Test-Session([string] $Name, $r, $Expected) {
    $all = Format-Run $r
    foreach ($part in $Expected.Keys) {
        $missing = @($Expected[$part] | Where-Object { $r.Out -cnotmatch $_ })
        Add-Result "gdb, $($Name): $part" (-not $missing) $(if ($missing) { "missing: $($missing -join ' and '). $all" } else { $Expected[$part] -join ' ' })
        if ($missing) { $all = '' }
    }
}
# The source is in a folder with a space and letters that no old code page has together.
$source = "$Work\$([char]0x11F)$([char]0x6D4B) src"
New-Item -ItemType Directory $source, "$Work\debug" | Out-Null
Copy-Item "$Work\parts.*", "$Work\debugged.cpp" $source
$lines = [IO.File]::ReadAllLines("$source\debugged.cpp")
function Get-Line([string] $Text) { 1 + [array]::IndexOf($lines, @($lines | Where-Object { $_.Contains($Text) })[0]) }
$built = (Test-Build 'a DLL with -g' $mywcpp @('-g', '-shared', "$source\parts.cpp", '-o', 'debug\parts.dll')) -and
    (Test-Build 'a program with -g' $mywcpp @('-g', '--mywc-dynamic', "$source\debugged.cpp", 'debug\parts.dll', '-o', 'debug\debugged'))
if ($built) {
    $r = Invoke-Proc $mywc (Get-Gdb @('break add if b == 3', 'run one "two words"', 'info args', 'backtrace', 'up', 'info locals', 'print *place',
            'watch total', 'continue', 'delete', "tbreak debugged.cpp:$(Get-Line 'over = true')", 'continue', 'info threads', 'thread apply all backtrace 30',
            'break parts_sort', 'continue', 'info sharedlibrary parts', 'tbreak in_order', 'continue', 'backtrace', 'delete', 'continue') @('debug\debugged.exe')) "typed here`n"
    Test-Session 'one session' $r ([ordered]@{
            'a breakpoint with a condition' = 'Breakpoint 1, add \(a=3, b=3\) at .*debugged\.cpp:', "(?m)^$(Get-Line 'int sum')\s+int sum = a \+ b;", '(?m)^a = 3\nb = 3$'
            'the calls before' = '(?m)^#0 +add \(a=3, b=3\)', '(?m)^#1 .* in main \(count=3, words='
            'variables' = 'total = 3', '(?m)^i = 3$', '\{x = 4, y = 5\}'
            'values of the C++ library' = 'typed = "typed here"', 'numbers = std::vector of length 3, capacity 3 = \{3, 1, 2\}', 'ages = std::map with 1 element = \{\["ada"\] = 36\}',
                'names = std::unordered_map with 1 element = \{\[7\] = "seven"\}', 'half = std::optional.* = \{\[contained value\] = 0\.5\}', 'place = std::unique_ptr<point>'
            'a variable that changes' = 'Hardware watchpoint 2: total\n\nOld value = 3\nNew value = 6'
            'threads' = '(?m)^\* 1 +.* main \(', 'wait_here \(number=1\)', 'wait_here \(number=2\)'
            'a breakpoint in a DLL' = 'Breakpoint \d+, parts_sort \(numbers=', '(?m)^\d+\s+std::sort\(numbers', '(?m)Yes +.*parts\.dll$'
            'calls between program and DLL' = '(?m)^#0 +in_order \(a=', '(?m)^#\d+ .* parts_sort \(', '(?m)^#\d+ .* main \('
            'typed input and arguments' = 'typed typed here, total 15, last word two words, 7\.5', 'exited normally'
        })
    [IO.File]::WriteAllText("$Work\typed.txt", "from a file`n")
    # The DLL returns to the code right after the call, and that can be the next line already.
    $call = Get-Line 'in the DLL'
    $r = Invoke-Proc $mywc (Get-Gdb @("tbreak debugged.cpp:$call", 'run < typed.txt', 'step', 'finish', 'continue') @('debug\debugged.exe'))
    Test-Session 'step by step' $r ([ordered]@{
            'into a DLL and back' = '(?m)^parts_sort \(numbers=', "(?m)^(0x\w+ in )?main \(.*debugged\.cpp:($call|$([int] $call + 1))$"
            'input from a file' = 'typed from a file, total 15'
        })
}
if (Test-Build 'a program that crashes' $mywc @('-g', 'crash.c', '-o', 'crash')) {
    $r = Invoke-Proc $mywc (Get-Gdb @('run', 'backtrace', 'kill') @('--args', 'crash.exe', 'null'))
    Test-Session 'a crash' $r ([ordered]@{ 'its line' = 'received signal SIGSEGV', '\*null = 1;', '(?m)^#0 +.*main \(argc=2' })
}
if (Test-Build 'a program without -g' $mywc @('crash.c', '-o', 'plain')) {
    $r = Invoke-Proc $mywc @('gdb', '-nh', '-batch', 'plain.exe')
    Add-Result 'gdb, a program without -g: what to do' ($r.Err -match 'plain\.exe was built without -g.*mywc -g') (Format-Run $r)
    $r = Invoke-Proc $mywc @('gdb', '-nh', '-batch', 'crash.exe')
    Add-Result 'gdb, a program with -g: no hint' ($r.Exit -eq 0 -and -not $r.Err) (Format-Run $r)
}

# A program that never ends by itself.
function Get-Left {
    @(Get-Process forever, gdb, debugged, crash -ErrorAction SilentlyContinue | Where-Object { $path = "$($_.Path)"; $path.StartsWith("$Work\") -or $path.StartsWith("$Install\") })
}
function Wait-Until([scriptblock] $Done) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not (& $Done) -and $clock.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 50 }
}
if (Test-Build 'a program that never ends' $mywc @('-g', 'forever.c', '-o', 'forever')) {
    # Ctrl+C in the console stops the program, and gdb goes on.
    $info = New-Object Diagnostics.ProcessStartInfo "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $info.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\ctrl-c.ps1`" -Program `"$mywc`" -Log `"$Work\ctrl-c.txt`" -Stop `"$Work\running.txt`""
    $info.EnvironmentVariables['MYWC_ARGUMENTS'] = (Get-Gdb @('run', 'info threads', 'print 6 * 7', 'kill') @('forever.exe') | ForEach-Object { ConvertTo-Arg $_ }) -join ' '
    $info.WorkingDirectory = $Work
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($info)
    $ended = $p.WaitForExit(60000)
    if (-not $ended) { $p.Kill() }
    $text = if (Test-Path "$Work\ctrl-c.txt") { [IO.File]::ReadAllText("$Work\ctrl-c.txt") } else { 'no log' }
    Add-Result 'gdb: Ctrl+C stops the program, not gdb' ($ended -and $p.ExitCode -eq 0 -and $text -match 'Thread 1 stopped|signal SIGINT' -and $text.Contains('$1 = 42')) "ended: $ended; $text"
    Wait-Until { -not (Get-Left) }
    $left = Get-Left
    Add-Result 'gdb: nothing stays behind' (-not $left) "left: $($left | ForEach-Object { $_.ProcessName })"
    $left | Stop-Process -Force

    # As if somebody closes mywc in the Task Manager: gdb and the program end too.
    Remove-Item "$Work\running.txt" -ErrorAction SilentlyContinue
    $run = Start-Proc $mywc (Get-Gdb @('run') @('forever.exe'))
    Wait-Until { (Test-Path "$Work\running.txt") -or $run.Process.HasExited }
    $there = @(Get-Left | ForEach-Object { $_.ProcessName } | Sort-Object)
    if (-not $run.Process.HasExited) { $run.Process.Kill() }
    Wait-Until { -not (Get-Left) }
    $left = Get-Left
    Add-Result 'gdb: nothing stays behind when mywc is killed' (($there -join ' ') -eq 'forever gdb' -and -not $left) "before: $($there -join ', '); left: $($left | ForEach-Object { $_.ProcessName })"
    $left | Stop-Process -Force
}

# --- Result -------------------------------------------------------------------
$failed = @($results | Where-Object { -not $_.Pass })
$total = "$($results.Count - $failed.Count) of $($results.Count) tests passed"
Write-Host "`n$total"
if ($Summary) {
    $lines = @("### Programs for Windows and the debugger: $total", '', '| Test | Result | Detail |', '|---|---|---|')
    $lines += @($results | Where-Object { $_.Test -notlike 'what it needs*' -or -not $_.Pass } | ForEach-Object {
            "| $($_.Test -replace '\|', '\|') | $(if ($_.Pass) { 'pass' } else { '**FAIL**' }) | $($_.Detail -replace '\|', '\|') |" })
    $lines += '', '**What finished programs need**, besides themselves:', '', '| Example | DLLs of Windows | Files next to it |', '|---|---|---|'
    $lines += $needs
    [IO.File]::AppendAllText($Summary, ($lines -join "`n") + "`n`n")
}
exit [int]($failed.Count -gt 0)
