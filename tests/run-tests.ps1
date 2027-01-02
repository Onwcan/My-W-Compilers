<#
.SYNOPSIS
  Tests a finished My_W_Compilers folder (the one that holds bin\mywc.exe).

.DESCRIPTION
  Builds and runs small programs with mywc and mywcpp and checks the results: the
  defaults, the run command and its cache, crash explanations, DLLs, doctor, and
  folders with non-English names. For the last one, the My_W_Compilers folder gets
  another name for a moment.
  Works in Windows PowerShell 5.1 and PowerShell 7. Exits with 1 if a test fails.

.PARAMETER PackageFamily
  Only for the Store package (test-msix.ps1): the name that Windows gave it. The commands
  and the cache are in other folders then, and the install folder can't be renamed.

.PARAMETER Tools
  Only with PackageFamily: toolchain\bin of the zip that the package was made from. Windows lets
  nobody start these programs in the package, so the tests use them to look at results.

.EXAMPLE
  .\run-tests.ps1 -Install C:\t\My_W_Compilers -Work C:\t\work
#>
param(
    [Parameter(Mandatory = $true)] [string] $Install,
    [Parameter(Mandatory = $true)] [string] $Work,
    [string] $PackageFamily,
    [string] $Tools,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$Install = (Resolve-Path $Install).Path
New-Item -ItemType Directory -Force $Work | Out-Null
# The space is on purpose: every test runs in a path that has one.
$Work = Join-Path (Resolve-Path $Work).Path ('test ' + (Get-Date -Format 'HHmmss'))
$tmp = Join-Path $Work 'tmp dir'
$appData = Join-Path $Work 'app data'
New-Item -ItemType Directory -Force $tmp, $appData | Out-Null
Copy-Item "$PSScriptRoot\src\*" $Work

$bin = if ($PackageFamily) { "$env:LOCALAPPDATA\Microsoft\WindowsApps" } else { Join-Path $Install 'bin' }
$mywc = Join-Path $bin 'mywc.exe'
$mywcpp = Join-Path $bin 'mywcpp.exe'
if (-not $PackageFamily) { $tools = Join-Path $Install 'toolchain\bin' }
$cacheName = if ($PackageFamily) { "Packages\$PackageFamily\LocalCache\My_W_Compilers\cache" } else { 'My_W_Compilers\cache' }
$cache = Join-Path $appData $cacheName

# Only mywc and Windows on PATH: no other compiler and no runtime DLLs.
$gitBash = "$env:ProgramFiles\Git\bin\bash.exe"
$env:PATH = "$bin;$env:SystemRoot\System32;$env:SystemRoot"
$env:TMP = $tmp
$env:TEMP = $tmp
$env:LOCALAPPDATA = $appData
foreach ($name in @('CPATH', 'C_INCLUDE_PATH', 'CPLUS_INCLUDE_PATH', 'LIBRARY_PATH', 'COMPILER_PATH', 'GCC_EXEC_PREFIX')) {
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
}

# When the console uses UTF-8, Windows PowerShell sends every program a byte order mark first.
if ([Console]::InputEncoding.GetPreamble()) { [Console]::InputEncoding = New-Object Text.UTF8Encoding $false }

$results = New-Object System.Collections.Generic.List[object]

function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    $Detail = ($Detail -replace '\s+', ' ').Trim()
    if ($Detail.Length -gt 400) { $Detail = $Detail.Substring(0, 400) + '...' }
    $results.Add([pscustomobject]@{ Test = $Name; Pass = $Pass; Detail = $Detail })
    $mark = if ($Pass) { 'PASS' } else { 'FAIL' }
    Write-Host ("[{0}] {1}: {2}" -f $mark, $Name, $Detail)
}

# Gives a folder or a file another name. Windows refuses that while the file, or any file in
# the folder, is open, and a virus scanner, for example, can open one for a moment. So this
# tries again for a while.
function Rename-Folder([string] $Path, [string] $NewName) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { Rename-Item -LiteralPath $Path $NewName; break } catch {
            if ($clock.Elapsed.TotalSeconds -gt 30) { throw "tried for 30 s: $_" }
        }
        Start-Sleep -Milliseconds 100
    }
}

# Quotes one argument the way Windows programs read it.
function ConvertTo-Arg([string] $a) {
    if ($a -ne '' -and $a -notmatch '[\s"]') { return $a }
    return '"' + (($a -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

function Start-Proc([string] $Exe, [string[]] $Arguments) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = ($Arguments | ForEach-Object { ConvertTo-Arg $_ }) -join ' '
    $psi.WorkingDirectory = $Work
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = New-Object Text.UTF8Encoding $false
    $psi.StandardErrorEncoding = New-Object Text.UTF8Encoding $false
    return [Diagnostics.Process]::Start($psi)
}

# Runs a program and returns its exit code, output, error output and time in ms.
function Invoke-Proc([string] $Exe, [string[]] $Arguments = @(), [string] $InputText = '') {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try { $p = Start-Proc $Exe $Arguments } catch {
        return [pscustomobject]@{ Exit = -1; Out = ''; Err = "didn't start: $($_.Exception.InnerException.Message)"; Ms = 0 }
    }
    $err = $p.StandardError.ReadToEndAsync()
    $p.StandardInput.Write($InputText)
    $p.StandardInput.Close()
    $out = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    [pscustomobject]@{ Exit = $p.ExitCode; Out = $out; Err = $err.Result; Ms = $clock.ElapsedMilliseconds }
}

function Format-Run($r) { 'exit {0} (0x{0:X8}), {1} ms: {2} {3}' -f $r.Exit, $r.Ms, $r.Out, $r.Err }

# Passes if the exit code fits and the output and error output contain these texts.
function Test-Run([string] $Name, $r, [int] $Exit, [string[]] $Out = @(), [string[]] $Err = @()) {
    $ok = $r.Exit -eq $Exit
    foreach ($t in $Out) { $ok = $ok -and $r.Out.Contains($t) }
    foreach ($t in $Err) { $ok = $ok -and $r.Err.Contains($t) }
    Add-Result $Name $ok (Format-Run $r)
}

# Builds a program with mywc or mywcpp, runs it and checks its output.
function Test-Build([string] $Name, [string] $Compiler, [string[]] $Arguments, [string] $Exe, [string[]] $Out) {
    $c = Invoke-Proc $Compiler $Arguments
    if ($c.Exit -ne 0 -or $c.Err) { Add-Result $Name $false "compiler: $(Format-Run $c)"; return }
    Test-Run $Name (Invoke-Proc (Join-Path $Work $Exe)) 0 $Out
}

function Get-Imports([string] $File) {
    $r = Invoke-Proc (Join-Path $tools 'objdump.exe') @('-p', $File)
    if ($r.Exit -ne 0) { return "unknown, because objdump failed: $(Format-Run $r)" }
    [regex]::Matches($r.Out, 'DLL Name:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() }
}

function Test-HasText([string] $File, [string] $Text) {
    if (-not (Test-Path $File)) { return $false }
    return [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($File)).Contains($Text)
}

# Gives a source file new contents and a time in the past, as if it was saved a while ago.
function Set-Source([string] $File, [string] $Text) {
    $path = Join-Path $Work $File
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    [IO.File]::WriteAllText($path, $Text)
    [IO.File]::SetLastWriteTime($path, (Get-Date).AddSeconds(-10))
}

# Some results depend on the processor, and on GitHub it isn't always the same one.
$pc = "$((Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()), Windows $([Environment]::OSVersion.Version)"
Write-Host "PC: $pc"

# Changes only the time of the source files, so that a build right after copying is cached.
Get-ChildItem $Work -File | ForEach-Object { $_.LastWriteTime = (Get-Date).AddMinutes(-5) }

# --- mywc itself --------------------------------------------------------------
$file = Join-Path $Install 'bin\mywc.exe'
$foreign = @(Get-Imports $file | Where-Object {
        $_ -notlike 'api-ms-win-*' -and $_ -notin @('kernel32.dll', 'kernelbase.dll', 'ntdll.dll', 'advapi32.dll', 'bcryptprimitives.dll', 'ws2_32.dll', 'userenv.dll') })
Add-Result 'mywc.exe needs only Windows' ($foreign.Count -eq 0) "other DLLs: $($foreign -join ', ')"
$traces = @(foreach ($f in @($file) + @(Get-ChildItem "$Install\share" -Recurse -File | ForEach-Object { $_.FullName })) {
        foreach ($t in @('runneradmin', 'D:\a\', 'D:/a/', $env:USERPROFILE)) { if (Test-HasText $f $t) { "$(Split-Path $f -Leaf): $t" } }
    })
Add-Result 'no traces of the build machine' ($traces.Count -eq 0) "found: $($traces -join ', ')"
$notices = Join-Path $Install 'NOTICES-for-your-programs.txt'
$missing = @(foreach ($t in 'MinGW-w64 runtime licensing', 'David M. Gay', 'Lockless Inc.') { if (-not (Test-HasText $notices $t)) { $t } })
if (-not (Test-HasText "$Install\share\licenses\rust-standard-library.html" 'Apache')) { $missing += "Rust's standard library" }
Add-Result 'license notices' ($missing.Count -eq 0) "missing: $($missing -join ', ')"
$info = @(foreach ($name in 'mywc', 'mywcpp') {
        $v = (Get-Item (Join-Path $Install "bin\$name.exe")).VersionInfo
        "$($v.ProductName) $($v.InternalName) $($v.FileVersion) $($v.ProductVersion) $($v.FileMajorPart).$($v.FileMinorPart).$($v.FileBuildPart)"
    })
$r = Invoke-Proc $mywc @('doctor')
$version = [regex]::Match($r.Out, '^mywc (\S+)').Groups[1].Value
Add-Result 'version info' ($version -and $info[0] -eq "My_W_Compilers mywc $version $version $version" -and
    $info[1] -eq "My_W_Compilers mywcpp $version $version $version") ($info -join '; ')
Test-Run 'help' (Invoke-Proc $mywc @('help')) 0 @('mywc run main.c')
Test-Run 'gcc options pass through' (Invoke-Proc $mywc @('-dumpmachine')) 0 @('x86_64-w64-mingw32')

# The same start as a double click, but with a hidden window. For a program that was
# downloaded, Windows would ask first and wait for an answer. So test-release.ps1's mark of
# a download comes off mywc.exe until both have started.
$mark = if (-not $PackageFamily) { Get-Content -LiteralPath $mywc -Stream Zone.Identifier -ErrorAction SilentlyContinue }
if ($mark) { Unblock-File -LiteralPath $mywc }
$psi = New-Object System.Diagnostics.ProcessStartInfo $mywc
$psi.UseShellExecute = $true
$psi.WindowStyle = 'Hidden'
$p = [Diagnostics.Process]::Start($psi)
$psi.Arguments = 'doctor' # as the installer's last page starts it; checked much later
$doctor = [Diagnostics.Process]::Start($psi)
if ($mark) { Set-Content -LiteralPath $mywc -Stream Zone.Identifier -Value $mark }
$waits = -not $p.WaitForExit(3000)
if ($waits) { $p.Kill() }
$r = Invoke-Proc $mywc
Add-Result 'a double click: the window stays open' ($waits -and $r.Exit -eq 1 -and $r.Err.Contains('mywc run main.c') -and
    -not $r.Err.Contains('Press Enter')) "waits: $waits; in a shell: $(Format-Run $r)"

# --- Building -----------------------------------------------------------------
Test-Build 'C' $mywc @('hello.c', '-o', 'hello') 'hello.exe' @('hello from C, 1.5 8')
Test-Build 'C without -o' $mywc @('hello.c') 'a.exe' @('hello from C')
Test-Build 'C++ with mywcpp' $mywcpp @('hello.cpp', '-o', 'hellopp') 'hellopp.exe' @('hello from C++, thread, exception')
Test-Build 'C++ with mywc' $mywc @('hello.cpp', '-o', 'hellopp2') 'hellopp2.exe' @('hello from C++, thread, exception')
Test-Build 'separate compile and link' $mywc @('-c', 'hello.c', '-o', 'hello.o') 'hello.exe' @('hello from C')
Test-Build 'link an object file' $mywc @('hello.o', '-o', 'hello_o') 'hello_o.exe' @('hello from C')
Set-Source 'options.rsp' "hello.c -o 'from a file'"
Test-Build 'options from a file' $mywc @('@options.rsp') 'from a file.exe' @('hello from C')
# Without mywc, as with CMake. gcc can link in a folder with a space only with a patch.
if (-not $PackageFamily) {
    Test-Build 'plain gcc' (Join-Path $tools 'gcc.exe') @('-static', 'hello.c', '-o', 'plain') 'plain.exe' @('hello from C')
    Test-Build 'plain g++' (Join-Path $tools 'g++.exe') @('-static', 'hello.cpp', '-o', 'plainpp') 'plainpp.exe' @('hello from C++, thread, exception')
}
$imports = @(Get-Imports (Join-Path $Work 'hellopp.exe'))
Add-Result 'programs need no runtime DLLs' ($imports -contains 'kernel32.dll' -and -not ($imports -like 'lib*')) "DLLs: $($imports -join ', ')"

Test-Build 'deep recursion' $mywc @('-O0', 'stack.c', '-o', 'stack') 'stack.exe' @('depth 100000')
$c = Invoke-Proc $mywc @('-O0', '--mywc-stack=1M', 'stack.c', '-o', 'small')
$r = Invoke-Proc (Join-Path $Work 'small.exe')
Add-Result '--mywc-stack' ($c.Exit -eq 0 -and $r.Exit -eq [int]0xC00000FD) (Format-Run $r)

$c = Invoke-Proc (Join-Path $tools 'windres.exe') @('own.rc', '-o', 'own.o')
$b = Invoke-Proc $mywc @('hello.c', 'own.o', '-o', 'own')
$own = (Test-HasText (Join-Path $Work 'own.exe') 'a.manifest.of.its.own') -and -not (Test-HasText (Join-Path $Work 'own.exe') 'activeCodePage')
Add-Result 'a manifest of its own replaces ours' ($b.Exit -eq 0 -and $own -and -not $b.Err) "windres $(Format-Run $c); build $(Format-Run $b)"

Set-Source 'inc dir\value.h' '#define VALUE 100'
Set-Source 'spaces.rc' "#include `"value.h`"`nVALUE RCDATA { `"text from a resource`" }"
$c = Invoke-Proc (Join-Path $tools 'windres.exe') @('-I', (Join-Path $Work 'inc dir'), (Join-Path $Work 'spaces.rc'), '-o', 'spaces.o')
Add-Result 'windres: folders with spaces' ($c.Exit -eq 0 -and (Test-HasText (Join-Path $Work 'spaces.o') 'text from a resource')) (Format-Run $c)

$path = $env:PATH
if (-not $PackageFamily) {
    Set-Source 'Makefile' "made.exe: hello.c`n`tgcc -static -o `$@ `$<`n"
    $env:PATH = "$tools;$path"
    Test-Build 'plain make' (Join-Path $tools 'make.exe') @() 'made.exe' @('hello from C')
    # Without a makefile, make has its own names for the compilers.
    Copy-Item (Join-Path $Work 'hello.c') (Join-Path $Work 'by_rule.c')
    Test-Build 'make alone: cc' (Join-Path $tools 'make.exe') @('-f', 'NUL', 'by_rule') 'by_rule.exe' @('hello from C')
    Set-Source 'by_rule_cpp.cpp' "#include <iostream>`nint main() { std::cout << `"hello from make`" << std::endl; }"
    Test-Build 'make alone: C++' (Join-Path $tools 'make.exe') @('-f', 'NUL', 'by_rule_cpp') 'by_rule_cpp.exe' @('hello from make')
    $env:PATH = $path
}

# --- GCC's other tools ----------------------------------------------------------------
# mywc starts all of them, so they work without gcc on PATH, and in the Store version too.
$words = @(Get-ChildItem "$Install\toolchain\bin\*.exe" | ForEach-Object { $_.BaseName })
$gcc = (Invoke-Proc $mywc @('no_tool', '--version')).Out # what a word that is no tool leads to
$broken = @(foreach ($word in $words) {
        $r = Invoke-Proc $mywc @($word, '--version')
        if ($r.Exit -lt 0 -or $r.Out -eq $gcc -or $r.Err.Contains('mywc:')) { "$word $(Format-Run $r)" }
    })
Add-Result 'every tool starts through mywc' ($words.Count -gt 40 -and $broken.Count -eq 0) "$($words.Count) tools; broken: $($broken -join '; ')"
Set-Source 'info.rc' @'
#include <windows.h>
1 VERSIONINFO
BEGIN
    BLOCK "StringFileInfo" {
        BLOCK "040904B0" {
            VALUE "FileVersion", "1.0" // without it, PowerShell shows no text at all
            VALUE "ProductName", "made with mywc"
        }
    }
    BLOCK "VarFileInfo" { VALUE "Translation", 0x409, 1200 }
END
'@
Set-Source 'part.c' 'int part(void) { return 1; }'
Set-Source 'tools.mk' @'
tools.exe: hello.c libpart.a info.o
	gcc -static hello.c info.o -L. -lpart -o $@
	@$(MAKE) -s -f tools.mk inner
libpart.a: part.c
	$(CC) -c part.c -o part.o
	ar rcs $@ part.o
info.o: info.rc
	windres $< $@
inner:
	@echo make called itself
'@
function Test-Info([string] $Name, $Build, [string] $Exe) {
    $file = Join-Path $Work $Exe
    $product = if (Test-Path $file) { (Get-Item $file).VersionInfo.ProductName }
    Test-Run $Name (Invoke-Proc $file) 0 @('hello from C')
    Add-Result "$($Name): the resources are in it" ($Build.Exit -eq 0 -and $product -eq 'made with mywc') "$product; $(Format-Run $Build)"
}
$r = Invoke-Proc $mywc @('make', '-f', 'tools.mk')
Test-Run 'mywc make: with itself, gcc, cc, ar and windres' $r 0 @('make called itself')
Test-Info 'mywc make' $r 'tools.exe'
Test-Run 'mywc make: its exit code' (Invoke-Proc $mywc @('make', '-f', 'tools.mk', 'nothing')) 2 @() @('No rule to make target')
Test-Run 'a tool can read input' (Invoke-Proc $mywc @('c++filt') "_Z3addii`n") 0 @('add(int, int)')
Test-Info '.rc files next to the code' (Invoke-Proc $mywc @('hello.c', 'info.rc', '-o', 'info')) 'info.exe'
Test-Run 'run: with an .rc file' (Invoke-Proc $mywc @('run', 'hello.c', 'info.rc')) 0 @('hello from C')
Test-Run 'an error in an .rc file' (Invoke-Proc $mywc @('hello.c', 'missing.rc', '-o', 'no')) 1 @() @('missing.rc')
Test-Build 'mywc gcc' $mywc @('gcc', '-static', 'hello.c', '-o', 'by_gcc') 'by_gcc.exe' @('hello from C')
Test-Build 'mywc g++' $mywc @('g++', '-static', 'hello.cpp', '-o', 'by_gpp') 'by_gpp.exe' @('hello from C++, thread, exception')
$own = @('hello.exe', 'by_gcc.exe' | Where-Object { Test-HasText (Join-Path $Work $_) 'activeCodePage' })
Add-Result 'mywc gcc: without the defaults of mywc' ("$own" -eq 'hello.exe') "UTF-8 is on in: $own"
Test-Run 'any other word is a file' (Invoke-Proc $mywc @('nothing_here')) 1 @() @('nothing_here')

# --- Next to another compiler -----------------------------------------------------
# One of Windows' programs stands in for all of its tools. tests/test-neighbours.ps1 uses real
# compilers, which only GitHub's PCs have.
$other = (New-Item -ItemType Directory (Join-Path $Work 'other compiler\bin')).FullName
foreach ($name in 'gcc', 'g++', 'cc', 'c++', 'cpp', 'as', 'ld', 'ar', 'ranlib', 'windres', 'gdb', 'make') {
    Copy-Item "$env:SystemRoot\System32\where.exe" "$other\$name.exe"
}
[IO.File]::WriteAllText("$other\libstdc++-6.dll", 'not a DLL')
Set-Source 'neighbour.cpp' "#include <iostream>`nint main() { std::cout << `"GCC `" << __GNUC__ << std::endl; }"
Set-Source 'neighbour.rc' '1 RCDATA { "text from a resource" }'
try {
    $env:PATH = "$other;$path"
    Test-Run 'another compiler first on PATH: run' (Invoke-Proc $mywcpp @('run', 'neighbour.cpp')) 0 @('GCC ')
    New-Item -ItemType Directory (Join-Path $Work 'neighbour') | Out-Null
    # The other compiler's DLL is no DLL, so the program starts only with ours, which mywc copies.
    $c = Invoke-Proc $mywcpp @('--mywc-dynamic', 'neighbour.cpp', '-o', 'neighbour\dll.exe')
    $r = if ($c.Exit) { $c } else { Invoke-Proc (Join-Path $Work 'neighbour\dll.exe') }
    Test-Run 'another compiler first on PATH: our DLLs' $r 0 @('GCC ')
    $c = Invoke-Proc (Join-Path $tools 'windres.exe') @('neighbour.rc', 'neighbour.o')
    Add-Result 'another compiler first on PATH: windres' ($c.Exit -eq 0 -and (Test-HasText (Join-Path $Work 'neighbour.o') 'text from a resource')) (Format-Run $c)
    $starts = 'These commands start other programs'
    $r = Invoke-Proc $mywc @('doctor')
    Add-Result 'doctor: another compiler' ($r.Out.Contains("mywc never uses them:`n       $other") -and -not $r.Out.Contains($starts)) (Format-Run $r)
    if (-not $PackageFamily) {
        # As after the installer's checkbox for gcc.
        $env:PATH = "$tools;$path;$other"
        $r = Invoke-Proc $mywc @('doctor')
        Add-Result 'doctor: gcc on PATH' ($r.Out.Contains('[ok] gcc, g++, gdb and make are on PATH too.') -and -not $r.Out.Contains($starts)) (Format-Run $r)
        $env:PATH = "$other;$tools;$path"
        $r = Invoke-Proc $mywc @('doctor')
        $missing = @($starts, "gcc: $other", "make: $other", 'g++ -static' | Where-Object { -not $r.Out.Contains($_) })
        Add-Result 'doctor: gcc on PATH, but another one comes first' ($r.Exit -eq 1 -and $missing.Count -eq 0) "missing: $($missing -join ' | ') ### $(Format-Run $r)"
    }
} finally { $env:PATH = $path }

# gdb's Python, which shows the vector's values, finds its files from gdb's own folder.
Set-Source 'values.cpp' "#include <vector>`nvoid stop_here() {}`nint main() { std::vector<int> numbers{1, 2, 3}; stop_here(); }"
if (-not $PackageFamily) {
    $c = Invoke-Proc (Join-Path $tools 'g++.exe') @('-g', '-O0', '-static', 'values.cpp', '-o', 'values')
    $r = Invoke-Proc (Join-Path $tools 'gdb.exe') @('-nh', '-batch', '-ex', 'break stop_here', '-ex', 'run', '-ex', 'up', '-ex', 'print numbers', '-ex', 'kill', 'values.exe')
    Add-Result 'plain gdb' ($c.Exit -eq 0 -and $r.Out.Contains('$1 = std::vector of length 3, capacity 3 = {1, 2, 3}')) "g++ $(Format-Run $c); gdb $(Format-Run $r)"
}

$r = Invoke-Proc $mywc @('bounds.cpp', 'missing.c', '-o', 'x')
Add-Result 'compiler errors' ($r.Exit -eq 1 -and $r.Err -match 'missing\.c') (Format-Run $r)
Test-Run 'unknown --mywc- option' (Invoke-Proc $mywc @('--mywc-typo', 'hello.c')) 1 @() @('--mywc-typo')

# --- UTF-8 --------------------------------------------------------------------
# The console starts with an old code page, as on every normal PC.
& "$env:SystemRoot\System32\chcp.com" 437 | Out-Null
$hasConsole = "$(& "$env:SystemRoot\System32\chcp.com")" -match '437'
$utf8 = if ($hasConsole) { 'program 65001, console output 65001, input 65001' } else { 'program 65001' }
Test-Build 'UTF-8 program and console' $mywc @('codepage.c', '-o', 'codepage') 'codepage.exe' @($utf8)
if ($hasConsole) {
    $after = "$(& "$env:SystemRoot\System32\chcp.com")"
    Add-Result 'the console gets its code page back' ($after -match '437') $after
}
$null = Invoke-Proc $mywc @('--mywc-no-utf8', 'codepage.c', '-o', 'nocodepage')
$r = Invoke-Proc (Join-Path $Work 'nocodepage.exe')
Add-Result '--mywc-no-utf8' ($r.Exit -eq 0 -and $r.Out -notmatch '65001') (Format-Run $r)

# --- DLLs ---------------------------------------------------------------------
New-Item -ItemType Directory -Force (Join-Path $Work 'dll') | Out-Null
$d = Invoke-Proc $mywcpp @('-shared', 'shapes.cpp', '-o', 'dll/shapes.dll')
$there = Test-Path (Join-Path $Work 'dll\libstdc++-6.dll')
Add-Result 'DLL with its runtime' ($d.Exit -eq 0 -and $there) (Format-Run $d)
$c = Invoke-Proc $mywcpp @('--mywc-dynamic', 'use_shapes.cpp', 'dll/shapes.dll', '-o', 'dll/use_shapes')
$r = Invoke-Proc (Join-Path $Work 'dll\use_shapes.exe')
Test-Run 'exception from a DLL (--mywc-dynamic)' $r 0 @('4 corners', 'caught: too few corners')

# --- run ----------------------------------------------------------------------
# Path and time of every exe with this name in the cache, as text: one line for each.
function Get-CachedExe([string] $Name) {
    (@(Get-ChildItem $cache -Recurse -Filter $Name -ErrorAction SilentlyContinue |
            ForEach-Object { "$($_.FullName) $($_.LastWriteTimeUtc.Ticks)" }) -join "`n")
}

Test-Run 'run: arguments, input, exit code' (Invoke-Proc $mywc @('run', 'args.c', '--', 'one', 'two words', 'a"b', '--time') "text`n") 42 `
    @('[one][two words][a"b][--time] input: text')
$first = Get-CachedExe 'args.exe'
$r = Invoke-Proc $mywc @('run', 'args.c') "again`n"
$second = Get-CachedExe 'args.exe'
Add-Result 'run: second time from the cache' ($r.Exit -eq 42 -and $r.Out.Contains('again') -and $first -and
    $first -eq $second) (Format-Run $r)
[IO.File]::WriteAllText((Join-Path $Work 'print.cpp'), "#include <print>`nint main() { std::println(`"{}`", `"hello from println`"); }`n")
Test-Run 'run: println of C++23' (Invoke-Proc $mywcpp @('run', '-std=c++23', 'print.cpp')) 0 @('hello from println')
[IO.File]::WriteAllText((Join-Path $Work 'module std.cpp'), "import std;`nint main() { std::println(`"{}`", std::vector{1, 2, 3}); }`n")
Test-Run 'run: import std' (Invoke-Proc $mywcpp @('run', '-std=c++23', '-fmodules', '--compile-std-module', 'module std.cpp')) 0 @('[1, 2, 3]')
Test-Run 'run: C++' (Invoke-Proc $mywcpp @('run', 'hello.cpp')) 0 @('hello from C++, thread, exception')

Set-Source 'multi\main.c' "#include <stdio.h>`n#include `"my value.h`"`nint util(void);`nint main(void) { printf(`"%d %d\n`", VALUE, util()); return 0; }"
Set-Source 'multi\my value.h' '#define VALUE 1'
Set-Source 'multi\util.c' 'int util(void) { return 10; }'
Test-Run 'run: several files with *' (Invoke-Proc $mywc @('run', 'multi/*.c')) 0 @('1 10')
$before = Get-CachedExe 'main.exe'
Test-Run 'run: several files again' (Invoke-Proc $mywc @('run', 'multi/*.c')) 0 @('1 10')
Add-Result 'run: several files from the cache' ($before -and (Get-CachedExe 'main.exe') -eq $before) "$before"
Set-Source 'multi\my value.h' '#define VALUE 2'
Test-Run 'run: changed header' (Invoke-Proc $mywc @('run', 'multi/*.c')) 0 @('2 10')
Set-Source 'multi\util.c' 'int util(void) { return 20; }'
Test-Run 'run: changed second file' (Invoke-Proc $mywc @('run', 'multi/*.c')) 0 @('2 20')
Add-Result 'run: the exe keeps its path' ((Get-CachedExe 'main.exe') -match '^[^\n]+$') "$(Get-CachedExe 'main.exe')"

# Two files with the same name in different folders.
Set-Source 'same\main.c' "#include <stdio.h>`nint a(void); int b(void);`nint main(void) { printf(`"%d %d\n`", a(), b()); return 0; }"
Set-Source 'same\a\util.c' 'int a(void) { return 1; }'
Set-Source 'same\b\util.c' 'int b(void) { return 1; }'
$same = @('run', 'same/main.c', 'same/a/util.c', 'same/b/util.c')
Test-Run 'run: files with the same name' (Invoke-Proc $mywc $same) 0 @('1 1')
Set-Source 'same\a\util.c' 'int a(void) { return 2; }'
Test-Run 'run: one of them changed' (Invoke-Proc $mywc $same) 0 @('2 1')

# A library of the user's own.
Set-Source 'lib\one.c' 'int one(void) { return 1; }'
Set-Source 'lib\main.c' "#include <stdio.h>`nint one(void);`nint main(void) { printf(`"one is %d\n`", one()); return 0; }"
function Build-Lib {
    $null = Invoke-Proc $mywc @('-c', 'lib/one.c', '-o', 'lib/one.o')
    $null = Invoke-Proc (Join-Path $tools 'ar.exe') @('rcs', 'lib/libone.a', 'lib/one.o')
    Get-Item (Join-Path $Work 'lib\libone.a') -ErrorAction SilentlyContinue |
        ForEach-Object { $_.LastWriteTime = (Get-Date).AddSeconds(-10) }
}
Build-Lib
Test-Run 'run: own library' (Invoke-Proc $mywc @('run', 'lib/main.c', '-Llib', '-lone')) 0 @('one is 1')
Set-Source 'lib\one.c' 'int one(void) { return 3; }'
Build-Lib
Test-Run 'run: changed library' (Invoke-Proc $mywc @('run', 'lib/main.c', '-Llib', '-lone')) 0 @('one is 3')

# --- Files that come later ----------------------------------------------------
# The compiler would take them now, so the program in the cache is too old. Each build has to
# be new exactly once: after that, the program comes from the cache again.
function Test-Later([string] $Name, [string[]] $Arguments, [string] $Value, [bool] $New = $true) {
    $before = Get-CachedExe 'main.exe'
    $r = Invoke-Proc $mywc (@('run') + $Arguments)
    $after = Get-CachedExe 'main.exe'
    $null = Invoke-Proc $mywc (@('run') + $Arguments)
    $again = Get-CachedExe 'main.exe'
    Add-Result "later: $Name" ($r.Exit -eq 0 -and $r.Out.Trim() -eq "value $Value" -and ($before -ne $after) -eq $New -and $again -eq $after) `
        "new: $($before -ne $after), then from the cache: $($again -eq $after); $(Format-Run $r)"
}
$show = "#include <stdio.h>`nint main(void) { printf(`"value %d\n`", VALUE); return 0; }"
Set-Source 'later\main.c' "#include `"value.h`"`n$show"
Set-Source 'later\b\value.h' '#define VALUE 10'
New-Item -ItemType Directory (Join-Path $Work 'later\a') | Out-Null
$later = @('later/main.c', '-Ilater/a', '-Ilater\new', '-Ilater/b')
Test-Later 'the header is in the last folder' $later '10'
Set-Source 'later\a\other.h' ''
Set-Source 'later\notes.txt' ''
Test-Later 'other new files change nothing' $later '10' $false
Set-Source 'later\new\value.h' '#define VALUE 15'
Test-Later 'a header in a folder that is new' $later '15'
Set-Source 'later\a\Value.H' '#define VALUE 20'
Test-Later 'a header in an earlier folder' $later '20'
Set-Source 'later\value.h' '#define VALUE 30'
Test-Later 'a header next to the file' $later '30'
Remove-Item (Join-Path $Work 'later\value.h')
Test-Later 'the header is gone again' $later '20'
Set-Source 'asks\main.c' "#if __has_include(`"config.h`")`n#define VALUE 2`n#else`n#define VALUE 1`n#endif`n$show"
Test-Later '__has_include without the file' @('asks/main.c') '1'
Set-Source 'asks\config.h' ''
Test-Later '__has_include with the file' @('asks/main.c') '2'
Set-Source 'own\main.c' "#include <limits.h>`n#ifndef VALUE`n#define VALUE 1`n#endif`n$show"
New-Item -ItemType Directory (Join-Path $Work 'own\a') | Out-Null
Test-Later 'a standard header' @('own/main.c', '-Iown/a') '1'
Set-Source 'own\a\limits.h' "#define VALUE 2`n#include_next <limits.h>"
Test-Later 'a header of the user instead' @('own/main.c', '-Iown/a') '2'
$file = Join-Path $Work 'own\a\limits.h'
$time = (Get-Item $file).LastWriteTimeUtc
Set-Source 'own\a\limits.h' "#define VALUE 3`n#include_next <limits.h>"
(Get-Item $file).LastWriteTimeUtc = $time
Test-Later 'other text, but the same size and time' @('own/main.c', '-Iown/a') '3'
(Get-Item $file).Attributes = 'Hidden'
Test-Later 'the same text with another attribute' @('own/main.c', '-Iown/a') '3' $false
# GCC doesn't say that the assembler reads a file, so this one is built every time.
Set-Source 'data\main.c' "#include <stdio.h>`n__asm__(`".data\ndata: .globl data\n.incbin \`"data/data.txt\`"\n.byte 0\n.text`");`nextern char data[];`nint main(void) { puts(data); return 0; }"
foreach ($text in 'one', 'two') {
    Set-Source 'data\data.txt' $text
    Test-Run "later: .incbin, $text" (Invoke-Proc $mywc @('run', 'data/main.c')) 0 @($text)
}

# --- C and C++ files together -------------------------------------------------
# mywc takes .c files for C, as gcc does. mywcpp takes them for C++, as g++ does.
Set-Source 'mixed\util.c' 'int answer(void) { int class = 42; return class; }'
Set-Source 'mixed\main.cpp' "#include <iostream>`nextern `"C`" int answer(void);`nint main() { std::cout << `"answer `" << answer() << std::endl; }"
foreach ($files in @(@('mixed/main.cpp', 'mixed/util.c'), @('mixed/util.c', 'mixed/main.cpp'))) {
    $r = Invoke-Proc $mywc ($files + @('-o', 'mixed/app'))
    if ($r.Exit -eq 0) { $r = Invoke-Proc (Join-Path $Work 'mixed\app.exe') @() }
    Test-Run "$($files[0]) first: C stays C" $r 0 @('answer 42')
}
Test-Run 'run: C and C++ files' (Invoke-Proc $mywc @('run', 'mixed/*.c*')) 0 @('answer 42')
Test-Run 'mywcpp: every file is C++' (Invoke-Proc $mywcpp @('mixed/main.cpp', 'mixed/util.c', '-o', 'mixed/app')) 1 @() @('util.c', 'error')
Set-Source 'mixed\plain.cpp' 'int answer(void); int main() { return answer(); }'
Test-Run 'C and C++ files without extern "C"' (Invoke-Proc $mywc @('mixed/plain.cpp', 'mixed/util.c', '-o', 'mixed/app')) 1 @() @('undefined reference', 'has extern "C" in front')

Test-Run 'run --time' (Invoke-Proc $mywc @('run', '--time', 'hello.c')) 0 @('hello from C') @('CPU time', 'peak memory')
Test-Run 'run --fast' (Invoke-Proc $mywc @('run', '--fast', 'hello.c')) 0 @('hello from C')
Test-Run 'run: reading past a vector' (Invoke-Proc $mywc @('run', 'bounds.cpp')) 0 @('read 0')
$r = Invoke-Proc $mywc @('run', '--debug', 'bounds.cpp')
Add-Result 'run --debug finds it' ($r.Exit -ne 0 -and $r.Err -match 'Assertion') (Format-Run $r)

Test-Run 'run: null pointer' (Invoke-Proc $mywc @('run', 'crash.c', '--', 'null')) ([int]0xC0000005) @('before') @('0xC0000005', 'access violation')
Test-Run 'run: divide by zero' (Invoke-Proc $mywc @('run', 'crash.c', '--', 'divide')) ([int]0xC0000094) @('before') @('divided an integer by zero')
$r = Invoke-Proc $mywc @('run', 'crash.c', '--', 'abort')
Add-Result 'run: abort' ($r.Exit -ne 0 -and $r.Out.Contains('before')) (Format-Run $r)
Test-Run 'run: stack overflow' (Invoke-Proc $mywc @('run', '--debug', '--mywc-stack=1M', 'stack.c')) ([int]0xC00000FD) @() @('stack overflow')
# How much stack Windows needs to report this depends on the PC. Without our reserve
# (mywc-utf8.c), this one ends with an access violation on every PC.
Test-Run 'run: stack overflow, large report' (Invoke-Proc $mywc @('run', '--debug', '--mywc-stack=1M', 'overflow.c')) ([int]0xC00000FD) @() @('stack overflow')

$r = Invoke-Proc $mywc @('run', 'server.c', '-lws2_32')
Test-Run 'run: a server, with a word about the firewall' $r 0 @('listening') @('Windows Firewall')
Set-Source 'server.c' ([IO.File]::ReadAllText((Join-Path $Work 'server.c')).Replace('"listening"', '"still listening"'))
$r = Invoke-Proc $mywc @('run', 'server.c', '-lws2_32')
Add-Result 'run: that word only once' ($r.Exit -eq 0 -and $r.Out.Contains('still listening') -and -not $r.Err) (Format-Run $r)

Test-Run 'run: missing file' (Invoke-Proc $mywc @('run', 'hello.c', 'word')) 1 @() @('there is no file word', '--')
Test-Run 'run: -o is refused' (Invoke-Proc $mywc @('run', 'hello.c', '-o', 'x')) 1 @() @('takes no -o')
Set-Source 'broken.c' 'int main(void) { return 0; }'
Test-Run 'run: before an error' (Invoke-Proc $mywc @('run', 'broken.c')) 0
Set-Source 'broken.c' 'int main(void) { return nothing; }'
Test-Run 'run: an error stops it' (Invoke-Proc $mywc @('run', 'broken.c')) 1 @() @('nothing')
Test-Run 'run: and still does' (Invoke-Proc $mywc @('run', 'broken.c')) 1 @() @('nothing')

# A program that is still running gets a new version, and ends together with its mywc.
$p = Start-Proc $mywc @('run', 'wait.c')
$line = $p.StandardOutput.ReadLine()
$source = [IO.File]::ReadAllText((Join-Path $Work 'wait.c'))
Set-Source 'wait.c' $source.Replace('version 1', 'version 2')
$r = Invoke-Proc $mywc @('run', 'wait.c')
Add-Result 'run: new version while the old one runs' ($line -eq 'version 1' -and $r.Exit -eq 0 -and $r.Out.Contains('version 2')) "$line, $(Format-Run $r)"
if (-not $p.HasExited) { $p.Kill() }
$p.WaitForExit()
Start-Sleep -Milliseconds 500
$left = @(Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith($cache, 'OrdinalIgnoreCase') })
Add-Result 'run: stopping mywc stops the program' ($line -eq 'version 1' -and $left.Count -eq 0) "still running: $($left.Count)"

# --- gdb and VS Code ----------------------------------------------------------
# Does what VS Code does with the files. test-vscode.ps1 uses the real one.
Test-Run 'init vscode' (Invoke-Proc $mywc @('init', 'vscode')) 0 @('ready for VS Code')
$settings = Join-Path $Work '.vscode'
New-Item -ItemType Directory -Force $settings | Out-Null # if init failed, the later tests still run
function Read-Settings([string] $Name, [string] $Source) {
    $base = [IO.Path]::GetFileNameWithoutExtension($Source)
    $text = (Get-Content (Join-Path $settings $Name) | Where-Object { $_ -notmatch '^\s*//' }) -join "`n"
    $text = $text.Replace('${file}', $Source).Replace('${fileDirname}\\', '').Replace('${fileBasenameNoExtension}', $base)
    try { $text | ConvertFrom-Json } catch { throw "$Name is no valid JSON: $_" }
}
try {
    $build, $run = (Read-Settings 'tasks.json' 'values.cpp').tasks
    $c = Invoke-Proc $mywc $build.args
    $debug = (Read-Settings 'launch.json' 'values.cpp').configurations[0]
    Add-Result 'VS Code: the build task' ($build.command -eq 'mywc' -and $c.Exit -eq 0 -and (Test-Path (Join-Path $Work $debug.program))) (Format-Run $c)
    $gdb = @('-nh', '-batch', '-ex', 'break stop_here', '-ex', 'run', '-ex', 'up', '-ex', 'print numbers', '-ex', 'kill', $debug.program)
    $shown = 'std::vector of length 3, capacity 3 = {1, 2, 3}'
    Test-Run 'gdb' (Invoke-Proc $mywc (@('gdb') + $gdb)) 0 @("`$1 = $shown")
    Test-Run 'VS Code: the debugger' (Invoke-Proc (Join-Path (Split-Path $mywc) $debug.miDebuggerPath) (@('--interpreter=mi') + $gdb)) 0 @('=breakpoint-created', $shown)
    # VS Code adds these three redirections to the program's own arguments.
    $c = Invoke-Proc $mywc @('-g', 'console.c', '-o', 'console.exe')
    $r = Invoke-Proc $mywc @('--interpreter=mi', '-nh', '-batch', '-ex', 'set args one "two words" 2>CON 1>CON <CON', '-ex', 'run', 'console.exe')
    $text = Get-Content (Join-Path $Work 'console.txt') -ErrorAction SilentlyContinue
    Add-Result 'VS Code: a full console while debugging' ($text -eq 'input 1, output 1, errors 1, arguments 2, last two words') "$text; compiler: $(Format-Run $c); gdb: $(Format-Run $r)"
    $run = (Read-Settings 'tasks.json' 'hello.cpp').tasks[1]
    Test-Run 'VS Code: the run task' (Invoke-Proc $mywc $run.args) 0 @('hello from C++')
    $asked = (Read-Settings 'c_cpp_properties.json' '').configurations[0].compilerPath
    $right = if ($PackageFamily) { '${env:LOCALAPPDATA}\Packages\' + $PackageFamily + '\LocalCache\My_W_Compilers\app\bin\mywc.exe' } else { 'mywc.exe' }
    $names = "$asked $((Read-Settings 'extensions.json' '').recommendations)"
    Add-Result 'VS Code: the other files' ($names -eq "$right ms-vscode.cpptools") $names
} catch { Add-Result 'VS Code: the files' $false "$_"; $asked = '' }
# VS Code asks the compiler these two questions for IntelliSense. First it looks for the file.
$asked = if ($PackageFamily) { $asked.Replace('${env:LOCALAPPDATA}', $appData) } else { $mywc }
Add-Result 'VS Code: the compiler is a file' ([IO.File]::Exists($asked)) $asked
Test-Run 'VS Code: headers and macros' (Invoke-Proc $asked @('-xc++', '-E', '-dM', '-Wp,-v', 'nul')) 0 @('#define __GNUC__ ', '#define __cplusplus ') @('include')
[IO.File]::WriteAllText((Join-Path $settings 'launch.json'), '{}')
Remove-Item (Join-Path $settings 'tasks.json') -ErrorAction SilentlyContinue
Test-Run 'init vscode: other settings stay' (Invoke-Proc $mywc @('init', 'vscode')) 1 @() @('launch.json')
Add-Result 'init vscode: and nothing is written' ([IO.File]::ReadAllText((Join-Path $settings 'launch.json')) -eq '{}' -and -not (Test-Path (Join-Path $settings 'tasks.json'))) $settings

# --- New versions -------------------------------------------------------------
# With a server on this PC in GitHub's place. A real update is in test-setup.ps1.
if ($PackageFamily) {
    Test-Run 'update: the Store does it' (Invoke-Proc $mywc @('update')) 0 @('comes from the Microsoft Store')
} else {
    $state = Join-Path $env:LOCALAPPDATA 'My_W_Compilers'
    $fake = (New-Item -ItemType Directory "$Work\fake GitHub").FullName
    $server = Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\update-server.ps1`" -Folder `"$fake`"" -WindowStyle Hidden -PassThru
    try {
        for ($i = 0; -not (Test-Path "$fake\port.txt") -and $i -lt 300; $i++) { Start-Sleep -Milliseconds 100 }
        function Set-Release([string] $Tag) { [IO.File]::WriteAllText("$fake\releases.json", "[{`"tag_name`":`"$Tag`",`"draft`":false,`"prerelease`":false,`"assets`":[]}]") }
        function Get-RequestCount { [regex]::Matches([IO.File]::ReadAllText("$fake\requests.txt"), '(?m)^GET ').Count }
        function Set-LongAgo { Get-Item "$state\update-check" -ErrorAction SilentlyContinue | ForEach-Object { $_.LastWriteTime = (Get-Date).AddDays(-2) } }
        $run = { Invoke-Proc $mywc @('run', 'hello.c') }
        Set-Release 'v99.0.0'
        $r = & $run
        Add-Result 'new version: nothing in captured output' ($r.Err -notmatch 'GitHub' -and -not (Test-Path "$state\update-check")) (Format-Run $r)
        # This also makes mywc act as in a terminal.
        $env:MYWC_TEST_SERVER = [IO.File]::ReadAllText("$fake\port.txt")
        $r = & $run
        Add-Result 'new version: explained before the first question' ($r.Err.Contains('mywc update off') -and (Get-RequestCount) -eq 0) (Format-Run $r)
        Set-LongAgo
        $r = & $run
        for ($i = 0; -not (Test-Path "$state\releases.json") -and $i -lt 200; $i++) { Start-Sleep -Milliseconds 100 }
        Start-Sleep -Milliseconds 500
        $sent = [IO.File]::ReadAllText("$fake\requests.txt").Trim() -replace '127\.0\.0\.1:\d+', 'SERVER' -replace "`n", '|'
        Add-Result 'new version: asks in the background' ((Get-RequestCount) -eq 1 -and -not $r.Err.Contains('99.0.0')) (Format-Run $r)
        Add-Result 'new version: sends only what PRIVACY.md says' ($sent -ceq 'GET /repos/Onwcan/My-W-Compilers/releases?per_page=20 HTTP/1.1|Host: SERVER|User-Agent: mywc|Accept: */*') $sent
        $r = & $run
        $again = & $run
        Start-Sleep -Milliseconds 500 # a second question would come in the background
        Add-Result 'new version: told once' ($r.Err.Contains('version 99.0.0 is out') -and -not $again.Err.Contains('99.0.0') -and (Get-RequestCount) -eq 1) "$(Get-RequestCount) asked; $(Format-Run $r) / $(Format-Run $again)"
        $off = Invoke-Proc $mywc @('update', 'off')
        Set-LongAgo
        $null = & $run
        Start-Sleep -Milliseconds 500
        $on = Invoke-Proc $mywc @('update', 'on')
        Add-Result 'update off and on' ($off.Exit -eq 0 -and $on.Exit -eq 0 -and (Get-RequestCount) -eq 1 -and -not (Test-Path "$state\update-check-off")) "$(Get-RequestCount) asked; $(Format-Run $off) / $(Format-Run $on)"
        Test-Run 'update: the zip shows the address' (Invoke-Proc $mywc @('update')) 0 @('comes from the zip', 'https://github.com/Onwcan/My-W-Compilers/releases/tag/v99.0.0')
        Set-Release 'v0.0.1'
        Test-Run 'update: nothing newer' (Invoke-Proc $mywc @('update')) 0 @('is the newest version')
        $env:MYWC_TEST_SERVER = '9' # nobody answers there
        Test-Run 'update: no connection' (Invoke-Proc $mywc @('update')) 1 @() @('nothing was changed', 'releases')
    } finally {
        if (-not $server.HasExited) { $server.Kill() }
        Remove-Item Env:MYWC_TEST_SERVER -ErrorAction SilentlyContinue
    }
}

# --- License notices ----------------------------------------------------------
$file = Join-Path $Work 'THIRD-PARTY-NOTICES.txt'
Test-Run 'notices' (Invoke-Proc $mywc @('notices')) 0 @('THIRD-PARTY-NOTICES.txt')
Add-Result 'notices: the right text' ((Test-Path $file) -and (Get-FileHash $file).Hash -eq (Get-FileHash $notices).Hash) $file
[IO.File]::WriteAllText($file, 'my own text')
Test-Run 'notices: other text stays' (Invoke-Proc $mywc @('notices')) 1 @() @("doesn't overwrite")
Add-Result 'notices: and is unchanged' ([IO.File]::ReadAllText($file) -eq 'my own text') $file

# --- Shells, doctor and the cache ---------------------------------------------
Push-Location $Work
try {
    $text = "$(& "$env:SystemRoot\System32\cmd.exe" /d /c 'mywc run args.c -- one "two words" < hello.c')"
    Add-Result 'cmd' ($LASTEXITCODE -eq 42 -and $text.Contains('[one][two words]')) "exit $LASTEXITCODE $text"
    $text = "$('from a pipe' | mywc run args.c -- one 'two words')"
    Add-Result 'PowerShell' ($LASTEXITCODE -eq 42 -and $text.Contains('[one][two words] input: from a pipe')) "exit $LASTEXITCODE $text"
    if (Test-Path $gitBash) {
        $text = "$(& $gitBash -c 'mywc args.c -o bash_args && ./bash_args one < hello.c; mywc run ./args.c -- one /two < hello.c')"
        Add-Result 'Git Bash' ($LASTEXITCODE -eq 42 -and $text.Contains('[one] input')) "exit $LASTEXITCODE $text"
    }
} finally { Pop-Location }

$r = Invoke-Proc $mywc @('doctor')
Add-Result 'doctor' ($r.Exit -in 0, 1 -and $r.Out -match 'GCC \d+\.\d+\.\d+ works' -and $r.Out.Contains('mywc is on PATH') -and
    $r.Out.Contains('Smart App Control') -and $r.Out.Contains('Windows Firewall')) (Format-Run $r)
$waits = -not $doctor.HasExited
if ($waits) { $doctor.Kill() }
Add-Result 'doctor in its own window: the window stays open' $waits "waits: $waits"
$env:CPATH = 'C:\old compiler\include'
Test-Run 'doctor finds a leftover variable' (Invoke-Proc $mywc @('doctor')) 1 @('CPATH', 'old compiler')
Remove-Item Env:CPATH
if (-not $PackageFamily) { # nobody can rename the files of a Store package
    # As if a virus scanner had removed it: it happened to windres.exe once.
    Rename-Folder (Join-Path $tools 'windres.exe') 'windres.away'
    try {
        Test-Run 'doctor finds a missing program' (Invoke-Proc $mywc @('doctor')) 1 @('windres.exe', 'virus scanner', '/releases', '/issues')
        Set-Source 'fails.c' 'int main(void) { return nothing; }'
        Test-Run 'a failed build mentions it' (Invoke-Proc $mywc @('fails.c')) 1 @() @('nothing', 'A part of My_W_Compilers is missing')
    } finally { Rename-Folder (Join-Path $tools 'windres.away') 'windres.exe' }
    $r = Invoke-Proc $mywc @('fails.c')
    Add-Result 'a failed build with all programs' ($r.Exit -eq 1 -and -not $r.Err.Contains('missing')) (Format-Run $r)
}
Test-Run 'cache clean' (Invoke-Proc $mywc @('cache', 'clean')) 0 @('Freed')
$left = @(Get-ChildItem $cache -ErrorAction SilentlyContinue)
Add-Result 'the cache is empty' ((Test-Path $cache) -and $left.Count -eq 0) "$($left.Count) left"
$left = @(Get-ChildItem $tmp)
Add-Result 'no temporary files left' ($left.Count -eq 0) "$(($left | ForEach-Object { $_.Name }) -join ', ')"

# --- Folders with non-English names -------------------------------------------
# As on a PC whose user name has such letters: the sources, the temporary folder and the
# cache are all below it. The name is made from character codes, because this repository
# is English only: Turkish, Greek and Chinese letters. No old Windows code page has them
# all, so tools that don't use UTF-8 or Unicode fail here.
$letters = -join ([char[]] (0x11F, 0x131, 0x15F, 0x130, 0x3A9, 0x6D4B, 0x8BD5))
$Work = Join-Path $Work "user $letters"
$env:TMP = Join-Path $Work 'tmp'
$env:TEMP = $env:TMP
$env:LOCALAPPDATA = Join-Path $Work 'app data'
$cache = Join-Path $env:LOCALAPPDATA $cacheName
New-Item -ItemType Directory -Force $env:TMP, $env:LOCALAPPDATA | Out-Null
Copy-Item "$PSScriptRoot\src\*" $Work

Test-Build 'folder name: C' $mywc @((Join-Path $Work 'hello.c'), '-o', (Join-Path $Work 'hello')) 'hello.exe' @('hello from C')
Test-Build 'folder name: C++' $mywcpp @((Join-Path $Work 'hello.cpp'), '-o', (Join-Path $Work 'hellopp')) 'hellopp.exe' @('hello from C++')
Test-Build 'folder name: LTO' $mywc @('-O2', '-flto', (Join-Path $Work 'hello.c'), '-o', (Join-Path $Work 'lto')) 'lto.exe' @('hello from C')
$d = Invoke-Proc $mywcpp @('-shared', (Join-Path $Work 'shapes.cpp'), '-o', (Join-Path $Work 'shapes.dll'))
Test-Build 'folder name: DLL' $mywcpp @('--mywc-dynamic', (Join-Path $Work 'use_shapes.cpp'), (Join-Path $Work 'shapes.dll'), '-o', (Join-Path $Work 'use_shapes')) `
    'use_shapes.exe' @('caught: too few corners')
$c = Invoke-Proc (Join-Path $tools 'windres.exe') @((Join-Path $Work 'own.rc'), '-o', (Join-Path $Work 'own.o'))
Add-Result 'folder name: windres' ($c.Exit -eq 0 -and (Test-Path (Join-Path $Work 'own.o'))) (Format-Run $c)
Set-Source 'broken.c' 'int main(void) { return nothing; }'
Test-Run 'folder name: in an error message' (Invoke-Proc $mywc @('-c', (Join-Path $Work 'broken.c'))) 1 @() @($letters, 'nothing')

$named = Join-Path $Work 'named'
Set-Source 'named\main.c' "#include <stdio.h>`n#include `"value.h`"`nint main(int argc, char **argv) { printf(`"%d %s\n`", VALUE, argc > 1 ? argv[1] : `"`"); return 0; }"
Set-Source 'named\value.h' '#define VALUE 1'
$run = @('run', (Join-Path $named 'main.c'), '--', $letters)
Test-Run 'folder name: run, and as an argument' (Invoke-Proc $mywc $run) 0 @("1 $letters")
$first = Get-CachedExe 'main.exe'
$r = Invoke-Proc $mywc $run
Add-Result 'folder name: run from the cache' ($r.Exit -eq 0 -and $first -and (Get-CachedExe 'main.exe') -eq $first) (Format-Run $r)
Set-Source 'named\value.h' '#define VALUE 2'
Test-Run 'folder name: run with a changed header' (Invoke-Proc $mywc $run) 0 @("2 $letters")

# mywc and its toolchain in such a folder. Nobody can rename the folder of a package.
if (-not $PackageFamily) {
    $renamed = Join-Path (Split-Path $Install) "My W $letters"
    try {
        Rename-Folder $Install (Split-Path $renamed -Leaf)
        $moved = Join-Path $renamed 'bin\mywc.exe'
        Test-Build 'folder name of mywc: C' $moved @('hello.c', '-o', 'moved') 'moved.exe' @('hello from C')
        Test-Build 'folder name of mywc: C++' $moved @('hello.cpp', '-o', 'movedpp') 'movedpp.exe' @('hello from C++')
        Test-Run 'folder name of mywc: run' (Invoke-Proc $moved @('run', 'hello.c')) 0 @('hello from C')
    } catch {
        Add-Result 'folder name of mywc' $false "$_"
    } finally {
        if (Test-Path -LiteralPath $renamed) {
            try { Rename-Folder $renamed (Split-Path $Install -Leaf) } catch { Add-Result 'folder name of mywc: old name again' $false "$_" }
        }
    }
}

# --- Result -------------------------------------------------------------------
$failed = @($results | Where-Object { -not $_.Pass })
$total = "$($results.Count - $failed.Count) of $($results.Count) tests passed"
Write-Host "`n$total"
if ($Summary) {
    $lines = @("### mywc: $total", '', "PC: $pc", '', '| Test | Result | Detail |', '|---|---|---|') + ($results | ForEach-Object {
            "| $($_.Test) | $(if ($_.Pass) { 'pass' } else { '**FAIL**' }) | $($_.Detail -replace '\|', '\|') |" })
    [IO.File]::AppendAllText($Summary, ($lines -join "`n") + "`n")
}
exit [int]($failed.Count -gt 0)
