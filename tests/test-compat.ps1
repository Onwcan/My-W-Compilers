<#
.SYNOPSIS
  Tests which C and C++ standards work, and that mywc builds the same as plain gcc.

.DESCRIPTION
  Three parts:
  - The programs in compat\ use the features of C11 to C++26, one line for each. They are built
    without and with optimization, and both must print the same.
  - Known gaps of the C library. A gap that isn't there anymore is a failure too, so that the
    list stays right.
  - mywc next to gcc with the same options: every option that mywc adds is named here, and
    everything else must be the same, byte for byte.
  Works in Windows PowerShell 5.1 and PowerShell 7. Exits with 1 if a test fails.

.PARAMETER Install
  The My_W_Compilers folder.

.EXAMPLE
  .\test-compat.ps1 -Install C:\t\My_W_Compilers -Work C:\t\work
#>
param(
    [Parameter(Mandatory = $true)] [string] $Install,
    [Parameter(Mandatory = $true)] [string] $Work,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$Install = (Resolve-Path $Install).Path.TrimEnd('\')
New-Item -ItemType Directory -Force $Work | Out-Null
$Work = (New-Item -ItemType Directory (Join-Path (Resolve-Path $Work).Path ('compat ' + (Get-Date -Format 'HHmmss')))).FullName
Copy-Item "$PSScriptRoot\compat\*" $Work
$tools = "$Install\toolchain\bin"
$mywc = "$Install\bin\mywc.exe"
$mywcpp = "$Install\bin\mywcpp.exe"
$env:PATH = "$Install\bin;$env:SystemRoot\System32;$env:SystemRoot"
$env:TMP = $env:TEMP = (New-Item -ItemType Directory "$Work\tmp").FullName
foreach ($name in 'CPATH', 'C_INCLUDE_PATH', 'CPLUS_INCLUDE_PATH', 'LIBRARY_PATH', 'COMPILER_PATH', 'GCC_EXEC_PREFIX') {
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
}

$results = New-Object System.Collections.Generic.List[object]
function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    $Detail = ($Detail -replace '\x1b\[[0-9;]*[mK]' -replace '\s+', ' ').Trim()
    $most = if ($Pass) { 300 } else { 4000 }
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
    if (-not $Run.Process.WaitForExit(300000)) { $Run.Process.Kill(); return [pscustomobject]@{ Exit = -1; Out = ''; Err = 'took more than 5 minutes' } }
    [pscustomobject]@{ Exit = $Run.Process.ExitCode; Out = $Run.Out.Result.Replace("`r`n", "`n"); Err = $Run.Err.Result.Replace("`r`n", "`n") }
}
function Invoke-Proc([string] $Exe, [string[]] $Arguments = @(), [string] $InputText = '') { Wait-Proc (Start-Proc $Exe $Arguments $InputText) }
function Format-Run($r) { "exit $($r.Exit): $($r.Out) $($r.Err)" }

# Runs many commands, as many at once as the PC has processors. Returns the results in order.
function Invoke-All([object[]] $Commands) {
    $runs = New-Object object[] $Commands.Count
    for ($i = 0; $i -lt $Commands.Count; $i++) {
        while (@($runs | Where-Object { $_ -and $_.Process -and -not $_.Process.HasExited }).Count -ge [Environment]::ProcessorCount) { Start-Sleep -Milliseconds 20 }
        $runs[$i] = Start-Proc $Commands[$i].Exe $Commands[$i].Arguments
    }
    foreach ($run in $runs) { Wait-Proc $run }
}

# --- The standards ------------------------------------------------------------
$clock = [Diagnostics.Stopwatch]::StartNew()
$programs = @(
    foreach ($standard in 'c11 201112', 'c17 201710') {
        "$standard c11-language.c language"
        "$standard c11-library.c library"
    }
    'c23 202311 c23-language.c language'
    'c23 202311 c23-library.c library'
    foreach ($standard in 'c++17 201703 cpp17', 'c++20 202002 cpp20', 'c++23 202302 cpp23') {
        "$standard-language.cpp language"
        "$standard-library.cpp library"
    }
    # GCC's number for C++26 until the standard is finished.
    'c++26 202400 cpp26.cpp both,-unfinished'
    'c17 201710 runtime.c while-it-runs'
    'c++17 201703 runtime.cpp while-it-runs'
) | ForEach-Object {
    $s = $_.Split(' ')
    [pscustomobject]@{ Standard = $s[0]; Number = $s[1]; File = $s[2]; Part = $s[3].Replace('-', ' ')
        Compiler = if ($s[2].EndsWith('.cpp')) { $mywcpp } else { $mywc } }
}
$commands = foreach ($p in $programs) {
    foreach ($level in '-O0', '-O2') {
        $warnings = if ($p.Standard -eq 'c++26') { @() } else { '-Wall', '-Wextra', '-pedantic' }
        @{ Exe = $p.Compiler; Program = $p; Name = "$($p.File)-$($p.Standard)$level.exe"
            Arguments = @("-std=$($p.Standard)", "-DSTANDARD=$($p.Number)L", $level) + $warnings + @($p.File, '-o', "$($p.File)-$($p.Standard)$level.exe") }
    }
}
$built = @(Invoke-All $commands)
$table = New-Object System.Collections.Generic.List[string]
for ($i = 0; $i -lt $commands.Count; $i += 2) {
    $p = $commands[$i].Program
    $name = "$($p.Standard) $($p.Part), $($p.File)"
    $bad = @($built[$i], $built[$i + 1] | Where-Object { $_.Exit -ne 0 -or $_.Err })
    if ($bad) { Add-Result $name $false "compiler: $(Format-Run $bad[0])"; continue }
    $plain = Invoke-Proc "$Work\$($commands[$i].Name)"
    $optimized = Invoke-Proc "$Work\$($commands[$i + 1].Name)"
    $good = @([regex]::Matches($plain.Out, '(?m)^ok: (.+)$') | ForEach-Object { $_.Groups[1].Value })
    $same = $plain.Out -ceq $optimized.Out
    $pass = $plain.Exit -eq 0 -and $optimized.Exit -eq 0 -and $good.Count -gt 5 -and $same -and -not $plain.Err -and -not $optimized.Err
    $detail = if ($pass) { "$($good.Count) features" } else { "-O0: $(Format-Run $plain) -O2: $(if ($same) { 'the same' } else { Format-Run $optimized })" }
    Add-Result $name $pass $detail
    $table.Add("| $($p.Standard) | $($p.Part) | [$($p.File)](https://github.com/Onwcan/My-W-Compilers/blob/main/tests/compat/$($p.File)) | $(($good -join '; ') -replace '\|', '\|') |")
}

$c = Invoke-Proc $mywcpp @('-std=c++20', '-fmodules', 'greeting.cppm', 'modules.cpp', '-o', 'modules')
$r = Invoke-Proc "$Work\modules.exe"
Add-Result 'c++20 modules' ($c.Exit -eq 0 -and $r.Exit -eq 0 -and $r.Out -eq "hello module`n") "compiler $(Format-Run $c) program $(Format-Run $r)"
$c = Invoke-Proc $mywcpp @('-std=c++23', '-fmodules', '-fsearch-include-path', 'bits/std.cc', 'import-std.cpp', '-o', 'import-std')
$r = Invoke-Proc "$Work\import-std.exe"
Add-Result 'c++23 import std' ($c.Exit -eq 0 -and $r.Exit -eq 0 -and $r.Out -eq "sorted [1, 2, 3]`n") "compiler $(Format-Run $c) program $(Format-Run $r)"

# --- Known gaps ---------------------------------------------------------------
# Not in mingw-w64's C library yet. When one of these compiles, it needs a real test above.
$gaps = @(
    @('c11', 'threads.h', '#include <threads.h>'),
    @('c11', 'aligned_alloc', '#include <stdlib.h>', 'void *p = aligned_alloc(64, 64);'),
    @('c11', 'CMPLX', '#include <complex.h>', 'double _Complex z = CMPLX(1, 2);'),
    @('c23', 'stdbit.h', '#include <stdbit.h>'),
    @('c23', 'memset_explicit', '#include <string.h>', 'char c; memset_explicit(&c, 0, 1);'),
    @('c23', 'strndup', '#include <string.h>', 'char *p = strndup("a", 1);'),
    @('c23', 'timegm', '#include <time.h>', 'struct tm t = {}; timegm(&t);'),
    @('c23', 'gmtime_r', '#include <time.h>', 'time_t t = 0; struct tm p; gmtime_r(&t, &p);'),
    @('c23', 'timespec_getres', '#include <time.h>', 'struct timespec t; timespec_getres(&t, TIME_UTC);'),
    @('c23', 'free_sized', '#include <stdlib.h>', 'free_sized(malloc(1), 1);'),
    @('c23', 'strfromd', '#include <stdlib.h>', 'char c[9]; strfromd(c, 9, "%g", 1.0);'),
    @('c23', 'mbrtoc8', '#include <uchar.h>', 'char8_t c; mbstate_t s = {}; mbrtoc8(&c, "a", 1, &s);')
)
$commands = foreach ($gap in $gaps) {
    $file = "gap-$($gap[1]).c"
    [IO.File]::WriteAllText("$Work\$file", "$($gap[2])`nint main(void) { $(if ($gap.Count -gt 3) { $gap[3] }) return 0; }`n")
    @{ Exe = $mywc; Arguments = @("-std=$($gap[0])", '-fsyntax-only', $file) }
}
$checked = @(Invoke-All $commands)
$closed = @(for ($i = 0; $i -lt $gaps.Count; $i++) { if ($checked[$i].Exit -ne 1 -or $checked[$i].Err -notmatch [regex]::Escape($gaps[$i][1])) { "$($gaps[$i][1]) ($(Format-Run $checked[$i]))" } })
Add-Result 'known gaps of the C library' ($closed.Count -eq 0) $(if ($closed) { "not as expected: $($closed -join ', ')" } else { ($gaps | ForEach-Object { $_[1] }) -join ', ' })

# --- The same as gcc ----------------------------------------------------------
# Every option that mywc adds or replaces, as gcc -### shows it.
$define = '-D __USE_MINGW_ANSI_STDIO=1'
$why = [ordered]@{
    $define = 'printf and scanf as in the C standard, for example with `long double`'
    '-Bstatic instead of -Bdynamic' = 'finished programs need no extra DLLs'
    '-lgcc_eh instead of -lgcc_s' = 'the same, for C++ exceptions'
    '-lstdc++exp' = '`std::println`, stack traces and `import std` work; other programs stay the same'
    '-latomic' = 'atomic variables of 16 bytes work; other programs stay the same'
    '--stack 268435456' = '256 MB of stack, like the generous default on Linux; only reserved, not used'
    'utf8\mywc-utf8.o' = 'the console shows UTF-8 text'
    'utf8\default-manifest.o instead of default-manifest.o' = 'the program itself uses UTF-8, for file names and for arguments'
    '-L utf8' = 'the folder of these two files'
}

[IO.File]::WriteAllText("$Work\same.c", "#include <stdio.h>`n#include `"same.h`"`nint main(void) { printf(`"%d %.2Lf\n`", NUMBER, 1.5L); return 0; }`n")
[IO.File]::WriteAllText("$Work\same.h", "#define NUMBER 7`nint twice(int n);`n")
[IO.File]::WriteAllText("$Work\second.c", "#include `"same.h`"`nint twice(int n) { int unused; return n * 2; }`n")
[IO.File]::WriteAllText("$Work\same.cpp", "#include <iostream>`n#include <stdexcept>`nint main() { try { throw std::runtime_error(`"x`"); } catch (std::exception &e) { std::cout << e.what() << std::endl; } }`n")
[IO.File]::WriteAllText("$Work\broken.c", "int main(void) { int x = `"text`"; return y; }`n")
[IO.File]::WriteAllText("$Work\missing.c", "int missing(void);`nint main(void) { return missing(); }`n")
[IO.File]::WriteAllText("$Work\options.txt", "-O1 -DEXTRA=`"two words`" same.c")
Copy-Item "$Work\same.c" "$Work\strange name.txt"

# Everything that gcc would start, word by word, without what differs in every run.
function Get-Words([string] $Exe, [string[]] $Arguments) {
    $r = Invoke-Proc $Exe (@('-###') + $Arguments)
    if ($r.Exit -ne 0) { throw "$Exe -###: $(Format-Run $r)" }
    $words = @($r.Err.Split("`n") | Where-Object { $_.StartsWith(' ') } | ForEach-Object { [regex]::Matches($_, '"((?:[^"\\]|\\.)*)"|(\S+)') } | ForEach-Object {
            ($_.Groups[1].Value + $_.Groups[2].Value).Replace('\\', '\').Replace('/', '\') -replace '\\cc\w{6}\.', '\ccTEMP.' })
    foreach ($word in $words) {
        # Our own files by their last folder, the others by their name alone.
        if ($word -match '^(-L)?.*\\share\\link\\(utf8)$') { "$($Matches[1]) utf8" }
        elseif ($word -match '\\share\\link\\(utf8\\[^\\]+\.o)$') { $Matches[1] }
        elseif ($word -match '\\([^\\]+\.o)$') { $Matches[1] }
        else { $word }
    }
}
function Get-Added([string] $Plain, [string] $Ours, [string[]] $Arguments) {
    $diff = @(Compare-Object @(Get-Words "$tools\$Plain.exe" $Arguments) @(Get-Words $Ours $Arguments) -CaseSensitive)
    $more = @($diff | Where-Object { $_.SideIndicator -eq '=>' } | ForEach-Object { $_.InputObject })
    $less = @($diff | Where-Object { $_.SideIndicator -eq '<=' } | ForEach-Object { $_.InputObject })
    $found = @(
        if ($more -ccontains '-D' -and $more -ccontains '__USE_MINGW_ANSI_STDIO=1') { $define; $more = @($more | Where-Object { $_ -cnotin '-D', '__USE_MINGW_ANSI_STDIO=1' }) }
        if ($more -ccontains '--stack' -and $more -ccontains '268435456') { '--stack 268435456'; $more = @($more | Where-Object { $_ -cnotin '--stack', '268435456' }) }
        foreach ($pair in @('-Bstatic', '-Bdynamic'), @('-lgcc_eh', '-lgcc_s'), @('utf8\default-manifest.o', 'default-manifest.o')) {
            if ($more -ccontains $pair[0] -and $less -ccontains $pair[1]) {
                "$($pair[0]) instead of $($pair[1])"
                # The linker gets the names of libraries a second time, for link-time optimization.
                $more = @($more | Where-Object { $_ -cne $pair[0] -and $_ -cne "-plugin-opt=-pass-through=$($pair[0])" })
                $less = @($less | Where-Object { $_ -cne $pair[1] -and $_ -cne "-plugin-opt=-pass-through=$($pair[1])" })
            }
        }
        $more
        $less | ForEach-Object { "without $_" }
    )
    @($found | Sort-Object -Unique)
}
$exe = @($why.Keys | Where-Object { $_ -notlike '-lgcc_eh*' -and $_ -ne '-lstdc++exp' })
$cases = @(
    @('compile C', 'gcc', $mywc, @('-c', '-O2', 'same.c'), @($define)),
    @('compile C++', 'g++', $mywcpp, @('-c', 'same.cpp'), @($define)),
    @('preprocess', 'gcc', $mywc, @('-E', 'same.c'), @($define)),
    @('dependencies', 'gcc', $mywc, @('-MM', 'same.c'), @($define)),
    @('C program', 'gcc', $mywc, @('same.c', '-o', 'x'), $exe),
    @('C++ program', 'g++', $mywcpp, @('same.cpp', '-o', 'x'), @($why.Keys)),
    @('C program with -static', 'gcc', $mywc, @('-static', 'same.c', '-o', 'x'), @($exe | Where-Object { $_ -notlike '-Bstatic*' })),
    @('DLL', 'gcc', $mywc, @('-shared', 'same.c', '-o', 'x.dll'), @($define, '-L utf8', '-latomic')),
    @('C++ DLL', 'g++', $mywcpp, @('-shared', 'same.cpp', '-o', 'x.dll'), @($define, '-L utf8', '-lstdc++exp', '-latomic')),
    @('C++ without its library', 'g++', $mywcpp, @('-static', '-nostdlib++', 'same.cpp', '-lstdc++', '-o', 'x'), @($exe | Where-Object { $_ -notlike '-Bstatic*' })),
    @('own printf setting', 'gcc', $mywc, @('-c', '-D__USE_MINGW_ANSI_STDIO=0', 'same.c'), @())
)
foreach ($case in $cases) {
    $added = @(Get-Added $case[1] $case[2] $case[3])
    $expected = @($case[4] | Sort-Object -Unique)
    Add-Result "what mywc adds: $($case[0])" (($added -join '|') -ceq ($expected -join '|')) $(if ($added) { $added -join '; ' } else { 'nothing' })
}

# Runs gcc with the one option that mywc adds, then mywc without it. Both must end the same way,
# say the same, and write the same files.
function Test-Same([string] $Name, [string] $Plain, [string] $Ours, [string[]] $Arguments, [string[]] $Files = @(), [int] $Exit = 0, [string] $InputText = '') {
    $Files | ForEach-Object { Remove-Item "$Work\$_" -ErrorAction SilentlyContinue }
    $a = Invoke-Proc "$tools\$Plain.exe" (@('-D__USE_MINGW_ANSI_STDIO=1') + $Arguments) $InputText
    $first = @($Files | ForEach-Object { if (Test-Path "$Work\$_") { (Get-FileHash "$Work\$_").Hash } else { "gcc made no $_" }; Remove-Item "$Work\$_" -ErrorAction SilentlyContinue })
    $b = Invoke-Proc $Ours $Arguments $InputText
    $second = @($Files | ForEach-Object { if (Test-Path "$Work\$_") { (Get-FileHash "$Work\$_").Hash } else { "mywc made no $_" } })
    # The linker's messages contain its full path and the names of temporary files.
    $texts = $a, $b | ForEach-Object { ($_.Out + $_.Err) -replace '\S*[\\/](ld|collect2)(\.exe)?:', '$1:' -replace '\S*[\\/]cc\w{6}\.', 'ccTEMP.' -replace 'gcc\.exe:', 'gcc:' }
    $ok = $a.Exit -eq $Exit -and $b.Exit -eq $Exit -and ($first -join ' ') -ceq ($second -join ' ') -and $texts[0] -ceq $texts[1]
    $detail = if ($ok) { "exit $Exit, $($Files.Count) files, $($texts[0].Length) characters of text" } else { "gcc $(Format-Run $a) $first; mywc $(Format-Run $b) $second" }
    Add-Result "same as gcc: $Name" $ok $detail
}
Test-Same '-E' gcc $mywc @('-E', 'same.c')
Test-Same '-S' gcc $mywc @('-S', '-O2', 'same.c') @('same.s')
Test-Same '-c with debug information' gcc $mywc @('-c', '-g', '-O2', 'same.c') @('same.o')
Test-Same '-c, C++' g++ $mywcpp @('-c', '-O2', 'same.cpp') @('same.o')
Test-Same '-c, C++ with mywc' g++ $mywc @('-c', '-O2', 'same.cpp') @('same.o')
# What these libraries promise: a program that uses nothing of them doesn't change. The linker
# writes the time into every program, except with this option, and the name into every DLL.
foreach ($case in @('a C program', 'gcc', 'same.c', '-static', @('-latomic')), @('a C++ program', 'g++', 'same.cpp', '-static', @('-lstdc++exp', '-latomic')),
    @('a C++ DLL', 'g++', 'same.cpp', '-shared', @('-lstdc++exp', '-latomic'))) {
    $parts = @($case[3], '-Wl,--no-insert-timestamp', '-D__USE_MINGW_ANSI_STDIO=1', $case[2], '-o', 'x.dll')
    Remove-Item "$Work\x.dll" -ErrorAction SilentlyContinue
    $c = Invoke-Proc "$tools\$($case[1]).exe" $parts
    $without = if (Test-Path "$Work\x.dll") { (Get-FileHash "$Work\x.dll").Hash; Remove-Item "$Work\x.dll" }
    $d = Invoke-Proc "$tools\$($case[1]).exe" ($parts + $case[4])
    $same = $without -and (Test-Path "$Work\x.dll") -and $without -eq (Get-FileHash "$Work\x.dll").Hash
    Add-Result "same as gcc: $($case[0]) next to one with $($case[4] -join ' ')" $same "$(Format-Run $c) $(Format-Run $d)"
}
Test-Same '-MMD' gcc $mywc @('-c', '-MMD', '-MF', 'same.d', 'same.c') @('same.o', 'same.d')
Test-Same 'options from a file' gcc $mywc @('-S', '@options.txt') @('same.s')
Test-Same '-x' gcc $mywc @('-x', 'c', '-S', 'strange name.txt', '-o', 'strange.s') @('strange.s')
Test-Same 'source from the input' gcc $mywc @('-x', 'c', '-S', '-', '-o', 'input.s') @('input.s') 0 "int f(void) { return 5; }`n"
Test-Same 'several files' gcc $mywc @('-c', '-std=c99', 'same.c', 'second.c') @('same.o', 'second.o')
Test-Same 'warnings' gcc $mywc @('-c', '-Wall', 'second.c') @('second.o')
Test-Same 'errors' gcc $mywc @('-c', 'broken.c') @() 1
$null = Invoke-Proc "$tools\gcc.exe" @('-c', 'missing.c')
Test-Same 'errors of the linker' gcc $mywc @('missing.o', '-o', 'missing.exe') @() 1
Test-Same 'a file that is not there' gcc $mywc @('nothing.c') @() 1
Test-Same '--version' gcc $mywc @('-dumpfullversion')

# The user's own options win over ours. What Windows reads from the finished program:
function Get-Header([string] $File) {
    $r = Invoke-Proc "$tools\objdump.exe" @('-p', $File)
    $stack = [regex]::Match($r.Out, 'SizeOfStackReserve\s+(\w+)').Groups[1].Value
    $system = [regex]::Match($r.Out, 'Subsystem\s+(\w+)').Groups[1].Value
    if ($stack) { "stack $([Convert]::ToInt64($stack, 16)), subsystem $([Convert]::ToInt32($system, 16))" } else { "objdump $(Format-Run $r)" }
}
foreach ($case in @('nothing', @(), 'stack 268435456, subsystem 3'), @('-Wl,--stack', @('-Wl,--stack,1048576'), 'stack 1048576, subsystem 3'),
    @('--mywc-stack', @('--mywc-stack=2M'), 'stack 2097152, subsystem 3'), @('-mwindows', @('-mwindows'), 'stack 268435456, subsystem 2'),
    @('-Wl,--subsystem', @('-Wl,--subsystem,windows'), 'stack 268435456, subsystem 2')) {
    $c = Invoke-Proc $mywc ($case[1] + @('same.c', '-o', 'header'))
    $header = Get-Header 'header.exe'
    Add-Result "own options: $($case[0])" ($c.Exit -eq 0 -and $header -eq $case[2]) "$header $($c.Err)"
}
$c = Invoke-Proc $mywc @('-Wl,-Map=same.map', '-s', 'same.c', '-o', 'mapped')
$r = Invoke-Proc "$tools\objdump.exe" @('-t', 'mapped.exe')
Add-Result 'own options: -Wl,-Map and -s' ($c.Exit -eq 0 -and (Test-Path "$Work\same.map") -and $r.Out.Contains('no symbols')) (Format-Run $c)

# --- Result -------------------------------------------------------------------
$failed = @($results | Where-Object { -not $_.Pass })
$total = "$($results.Count - $failed.Count) of $($results.Count) tests of the standards and of mywc next to gcc passed"
Write-Host "`n$total in $([int] $clock.Elapsed.TotalSeconds) s"
if ($Summary) {
    $version = (Invoke-Proc "$tools\gcc.exe" @('-dumpfullversion')).Out.Trim()
    $lines = @("### $total", '')
    if ($failed) { $lines += @('| Failed | Details |', '|---|---|') + @($failed | ForEach-Object { "| $($_.Test) | $($_.Detail -replace '\|', '\|') |" }) + '' }
    $lines += "**What works with GCC $version**, without and with optimization:", '', '| Standard | Part | Example | Features |', '|---|---|---|---|'
    $lines += $table
    $lines += '', "**Not in the C library yet:** $(($gaps | ForEach-Object { "``$($_[1])`` ($($_[0]))" }) -join ', ')", ''
    $lines += '**What mywc adds to gcc''s options:**', '', '| Option | Why |', '|---|---|'
    $lines += $why.Keys | ForEach-Object { "| ``$_`` | $($why[$_]) |" }
    [IO.File]::AppendAllLines($Summary, [string[]] ($lines + ''))
}
exit [int]($failed.Count -gt 0)
