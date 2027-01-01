<#
.SYNOPSIS
  Tests a finished toolchain folder (the one that holds bin\gcc.exe).

.DESCRIPTION
  Checks the tool versions, and that the toolchain is fully native and
  self-contained: only x64 Windows programs, no DLLs besides Windows' own and the
  shipped ones, UCRT as the C runtime, no libraries or folders from the build
  machine, and no other compiler's folders searched. Also that every exe has the
  UTF-8 manifest and that the static libraries have no debug info.
  Then compiles and runs small C and C++ programs (static and dynamic linking,
  threads, exceptions, OpenMP, LTO, precompiled headers, make and gdb), and checks
  gdb's built-in Python and its pretty-printers for the C++ standard library.
  Also tries mingw-w64's tools (gendef, genidl, widl), checks that every
  component's license files are there, and runs gcc, g++ and windres from a folder
  with a space in its name: the toolchain's folder gets another name for a moment.

  Works in Windows PowerShell 5.1 and PowerShell 7. Exits with 1 if a test fails.

.PARAMETER CleanPC
  Also fails if this isn't a clean Windows 11 PC: a client edition without
  compilers, MSYS2, Cygwin, WSL distributions, Python, Git or the Visual C++
  runtime. For release candidates (see README.md).

.EXAMPLE
  .\run-tests.ps1 -Toolchain C:\t\mingw64 -Work C:\t\test-work
#>
param(
    [Parameter(Mandatory = $true)] [string] $Toolchain,
    [Parameter(Mandatory = $true)] [string] $Work,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY,
    [switch] $CleanPC
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$Toolchain = (Resolve-Path $Toolchain).Path
$bin = Join-Path $Toolchain 'bin'
$src = Join-Path $PSScriptRoot 'src'
if (-not (Test-Path (Join-Path $bin 'gcc.exe'))) { throw "no bin\gcc.exe in $Toolchain" }

New-Item -ItemType Directory -Force $Work | Out-Null
$Work = (Resolve-Path $Work).Path
$tmp = Join-Path $Work 'tmp'
New-Item -ItemType Directory -Force $tmp | Out-Null

# Only this toolchain and Windows itself on PATH (CI runners have other GCCs), and no
# variables that point compilers, make or Python to other folders.
$originalPath = $env:PATH
$env:PATH = "$bin;$env:SystemRoot\System32;$env:SystemRoot"
$env:TMP = $tmp
$env:TEMP = $tmp
foreach ($name in @('CPATH', 'C_INCLUDE_PATH', 'CPLUS_INCLUDE_PATH', 'LIBRARY_PATH', 'COMPILER_PATH',
        'GCC_EXEC_PREFIX', 'CC', 'CXX', 'CFLAGS', 'CXXFLAGS', 'LDFLAGS', 'MAKEFLAGS', 'SHELL', 'MSYSTEM',
        'PYTHONHOME', 'PYTHONPATH')) {
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
}

$results = New-Object System.Collections.Generic.List[object]

function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    $results.Add([pscustomobject]@{ Test = $Name; Pass = $Pass; Detail = $Detail })
    $mark = if ($Pass) { 'PASS' } else { 'FAIL' }
    Write-Host ("[{0}] {1}: {2}" -f $mark, $Name, $Detail)
}

# Gives a folder another name. Windows refuses that while any file below it is open, and a
# virus scanner, for example, can open one for a moment. So this tries again for a while.
function Rename-Folder([string] $Path, [string] $NewName) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { Rename-Item -LiteralPath $Path $NewName; break } catch {
            if ($clock.Elapsed.TotalSeconds -gt 30) { throw "tried for 30 s: $_" }
        }
        Start-Sleep -Milliseconds 100
    }
}

# Quotes one argument the way CommandLineToArgvW reads it.
function ConvertTo-Arg([string] $a) {
    if ($a -ne '' -and $a -notmatch '[\s"]') { return $a }
    $sb = New-Object System.Text.StringBuilder
    [void] $sb.Append('"')
    $slashes = 0
    $bs = [char] '\'
    foreach ($c in $a.ToCharArray()) {
        if ($c -eq $bs) { $slashes++; continue }
        if ($c -eq [char] '"') { [void] $sb.Append($bs, 2 * $slashes + 1) }
        elseif ($slashes) { [void] $sb.Append($bs, $slashes) }
        $slashes = 0
        [void] $sb.Append($c)
    }
    [void] $sb.Append($bs, 2 * $slashes)
    [void] $sb.Append('"')
    return $sb.ToString()
}

# Runs a program and returns its exit code, merged output and time in ms.
function Invoke-Proc([string] $Exe, [string[]] $Arguments = @(), [string] $Dir = $Work) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = ($Arguments | ForEach-Object { ConvertTo-Arg $_ }) -join ' '
    $psi.WorkingDirectory = $Dir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = [Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $out = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    $sw.Stop()
    [pscustomobject]@{ Exit = $p.ExitCode; Output = ($out + $errTask.Result); Ms = $sw.ElapsedMilliseconds }
}

# An exit code as decimal and hex: a crash shows as 0xC0000005 and the like.
function Format-Exit([int] $Code) { 'exit {0} (0x{0:X8})' -f $Code }

function Tool([string] $Name) { Join-Path $bin $Name }

# True if bin\$Name exists; otherwise records a failed test.
function Test-Tool([string] $Name, [string] $TestName) {
    if (Test-Path (Tool $Name)) { return $true }
    Add-Result $TestName $false "$Name missing"
    return $false
}

function Test-Contains([string] $Text, [string[]] $Expected) {
    foreach ($e in $Expected) { if (-not $Text.Contains($e)) { return $false } }
    return $true
}

function Get-Imports([string] $File) {
    $r = Invoke-Proc (Tool 'objdump.exe') @('-p', $File)
    [regex]::Matches($r.Output, 'DLL Name:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() }
}

# DLLs that are part of every Windows 11, and that the toolchain and its programs may
# use. This is a list and not a look into System32, because developer tools add files
# there (vcruntime140.dll, for example). msvcrt.dll, the old C runtime, is missing on
# purpose: everything uses UCRT (the api-ms-win-crt-* names).
$windowsDlls = @('advapi32.dll', 'bcrypt.dll', 'iphlpapi.dll', 'kernel32.dll', 'rpcrt4.dll', 'user32.dll',
    'version.dll', 'ws2_32.dll')
function Test-SystemDll([string] $Dll) {
    return ($Dll -like 'api-ms-win-*') -or ($windowsDlls -contains $Dll)
}

function Test-HasText([string] $File, [string] $Text) {
    $bytes = [IO.File]::ReadAllBytes($File)
    return [Text.Encoding]::ASCII.GetString($bytes).Contains($Text)
}

# What kind of program a file is, from its first bytes: 'x64', 'not a Windows program'
# or the machine number of another Windows program type.
function Get-ProgramKind([string] $File) {
    $r = New-Object IO.BinaryReader ([IO.File]::OpenRead($File))
    try {
        $size = $r.BaseStream.Length
        if ($size -lt 64 -or $r.ReadUInt16() -ne 0x5A4D) { return 'not a Windows program' }
        $r.BaseStream.Position = 0x3C
        $pe = $r.ReadUInt32()
        if ($pe + 6 -gt $size) { return 'not a Windows program' }
        $r.BaseStream.Position = $pe
        if ($r.ReadUInt32() -ne 0x4550) { return 'not a Windows program' }
        $machine = $r.ReadUInt16()
        if ($machine -eq 0x8664) { return 'x64' }
        return 'machine 0x{0:X4}' -f $machine
    } finally { $r.Dispose() }
}

# The build time in a program's header, in seconds since 1970.
function Get-BuildTime([string] $File) {
    $r = New-Object IO.BinaryReader ([IO.File]::OpenRead($File))
    try {
        $r.BaseStream.Position = 0x3C
        $r.BaseStream.Position = $r.ReadUInt32() + 8
        return $r.ReadUInt32()
    } finally { $r.Dispose() }
}

# The first two bytes of a file as text ('' for a shorter file).
function Get-Magic([string] $File) {
    $f = [IO.File]::OpenRead($File)
    try {
        $b = New-Object byte[] 2
        if ($f.Read($b, 0, 2) -lt 2) { return '' }
        return [Text.Encoding]::ASCII.GetString($b)
    } finally { $f.Dispose() }
}

# Joins up to 12 problems for a result line.
function Format-List([string[]] $Items) {
    $text = ($Items | Select-Object -First 12) -join ', '
    if ($Items.Count -gt 12) { $text += " and $($Items.Count - 12) more" }
    return $text
}

# Everything that keeps this PC from counting as a clean Windows 11.
function Get-CleanPCProblems {
    $os = Get-CimInstance Win32_OperatingSystem
    if ($os.ProductType -ne 1 -or [int] $os.BuildNumber -lt 22000) { "not Windows 11: $($os.Caption)" }
    $env:PATH = $originalPath
    try {
        # Windows itself has a python.exe that opens the Store, and WSL's bash.exe.
        foreach ($c in Get-Command @('gcc', 'g++', 'cc', 'clang', 'cl', 'make', 'mingw32-make', 'cmake', 'ninja',
                'gdb', 'git', 'python', 'python3', 'py', 'perl', 'bash', 'sh') -CommandType Application -All -ErrorAction SilentlyContinue) {
            if ($c.Source -notlike '*\Microsoft\WindowsApps\*' -and $c.Source -notlike "$env:SystemRoot\*") { "on PATH: $($c.Source)" }
        }
    } finally { $env:PATH = "$bin;$env:SystemRoot\System32;$env:SystemRoot" }
    foreach ($d in @('C:\msys64', 'C:\msys32', 'C:\MinGW', 'C:\mingw64', 'C:\cygwin', 'C:\cygwin64',
            "$env:ProgramFiles\Git", "$env:ProgramFiles\LLVM", "$env:ProgramFiles\Microsoft Visual Studio",
            "${env:ProgramFiles(x86)}\Microsoft Visual Studio", "${env:ProgramFiles(x86)}\Windows Kits\10\Include",
            "$env:SystemRoot\System32\vcruntime140.dll")) {
        if (Test-Path $d) { "found: $d" }
    }
    if (Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue) { 'a WSL distribution' }
}

# Compiles with the given tool and arguments, then runs the result and checks
# that its output contains every expected string.
function Test-Program([string] $Name, [string] $Compiler, [string[]] $CompileArgs, [string] $ExeName, [string[]] $Expected) {
    $c = Invoke-Proc (Tool $Compiler) $CompileArgs
    if ($c.Exit -ne 0) { Add-Result $Name $false "compile failed (exit $($c.Exit)): $($c.Output.Trim())"; return }
    $r = Invoke-Proc (Join-Path $Work $ExeName)
    $ok = ($r.Exit -eq 0) -and (Test-Contains $r.Output $Expected)
    Add-Result $Name $ok ("compile {0} ms; exit {1}; output: {2}" -f $c.Ms, $r.Exit, ($r.Output.Trim() -replace '\r?\n', ' | '))
}

Copy-Item (Join-Path $src '*') $Work -Force

# --- 0. Clean PC (release candidates only) -----------------------------------
if ($CleanPC) {
    $problems = @(Get-CleanPCProblems | Sort-Object -Unique)
    Add-Result 'clean Windows 11 PC' ($problems.Count -eq 0) $(
        if ($problems.Count -eq 0) { 'no development tools or Visual C++ runtime found' } else { Format-List $problems })
}

# --- 1. Versions -------------------------------------------------------------
foreach ($t in @(
        @('gcc.exe', '--version'), @('g++.exe', '--version'), @('as.exe', '--version'),
        @('ld.exe', '--version'), @('gdb.exe', '--version'), @('gdbserver.exe', '--version'),
        @('mingw32-make.exe', '--version'), @('widl.exe', '-V'))) {
    $path = Tool $t[0]
    if (-not (Test-Path $path)) { Add-Result "version $($t[0])" $false 'missing'; continue }
    $r = Invoke-Proc $path @($t[1])
    $lines = @($r.Output.Trim() -split '\r?\n')
    $detail = $lines[0]
    # The last line shows whether the program got through its output.
    if ($r.Exit -ne 0) { $detail += "; $(Format-Exit $r.Exit); last line: $($lines[-1])" }
    Add-Result "version $($t[0])" ($r.Exit -eq 0) $detail
}
$v = Invoke-Proc (Tool 'gcc.exe') @('-v')
$cfg = ([regex]::Match($v.Output, 'Configured with: .*')).Value
Write-Host $cfg

# --- 2. Fully native and self-contained --------------------------------------
$exes = @(Get-ChildItem (Join-Path $Toolchain 'bin'), (Join-Path $Toolchain 'libexec') -Recurse -Filter '*.exe' -File)
$allFiles = @(Get-ChildItem $Toolchain -Recurse -File)
$programs = @($allFiles | Where-Object { @('.exe', '.dll', '.pyd') -contains $_.Extension })

# Only x64 Windows programs: no Linux programs anywhere, and no shell scripts where
# the tools are.
$notNative = @($programs | ForEach-Object {
        $kind = Get-ProgramKind $_.FullName
        if ($kind -ne 'x64') { "$($_.Name): $kind" }
    })
$notNative += @($allFiles | Where-Object { $_.Extension -ne '.py' } | ForEach-Object {
        $magic = Get-Magic $_.FullName
        $toolFolder = $_.FullName -like "$bin\*" -or $_.FullName -like "$Toolchain\libexec\*"
        if ($magic -eq ([char] 0x7F + 'E')) { "$($_.Name): Linux program" }
        elseif ($magic -eq '#!' -and $toolFolder) { "$($_.Name): script" }
    })
Add-Result 'only native x64 Windows programs' ($notNative.Count -eq 0) $(
    if ($notNative.Count -eq 0) { "$($programs.Count) programs and DLLs, $($allFiles.Count) files checked" } else { Format-List $notNative })

# Every program has the same build time, so it stays the same file until its code changes.
$expected = [regex]::Match((Get-Content -Raw (Join-Path $Toolchain 'share\mywc\toolchain-info.txt')), '(?m)^program time:\s+(\S+)').Groups[1].Value
$wrongTime = @($programs | ForEach-Object {
        $time = ([DateTime] '1970-01-01').AddSeconds((Get-BuildTime $_.FullName)).ToString('s') + 'Z'
        if ($time -ne $expected) { "$($_.Name): $time" }
    })
Add-Result 'every program has the fixed build time' ($expected -and $wrongTime.Count -eq 0) $(
    if ($wrongTime.Count -eq 0) { "$expected in $($programs.Count) programs and DLLs" } else { "not '$expected': $(Format-List $wrongTime)" })

# Every DLL that is needed is part of Windows 11 or in bin.
$notFound = @{}
foreach ($f in $programs) {
    foreach ($dll in Get-Imports $f.FullName) {
        if (-not (Test-SystemDll $dll) -and -not (Test-Path (Join-Path $bin $dll))) { $notFound["$($f.Name) -> $dll"] = $true }
    }
}
Add-Result 'no DLLs needed besides Windows 11 and ours' ($notFound.Count -eq 0) $(
    if ($notFound.Count -eq 0) { "$($programs.Count) programs and DLLs checked" } else { Format-List @($notFound.Keys | Sort-Object) })

# The exes are static: of our own DLLs they may need none.
$notStatic = @($exes | ForEach-Object {
        foreach ($dll in Get-Imports $_.FullName) { if (-not (Test-SystemDll $dll)) { "$($_.Name) -> $dll" } }
    } | Sort-Object -Unique)
Add-Result 'shipped exes are static' ($notStatic.Count -eq 0) $(
    if ($notStatic.Count -eq 0) { "$($exes.Count) exes checked" } else { Format-List $notStatic })

# No folders or names of the build machine, in any file but the build report and the
# manuals.
$buildTraces = New-Object regex ('/home/runner|/home/[a-z]+/mywc|/mnt/[a-z]/|[\\/]_temp[\\/]|host-deps|static\.specs|msys64|/ucrt64|linux-gnu',
    [Text.RegularExpressions.RegexOptions]::Compiled)
$latin1 = [Text.Encoding]::GetEncoding(28591)
$traces = @($allFiles | Where-Object { $_.FullName -notmatch '\\share\\(info|man|licenses|mywc)\\' } | ForEach-Object {
        $m = $buildTraces.Match($latin1.GetString([IO.File]::ReadAllBytes($_.FullName)))
        if ($m.Success) { "$($_.FullName.Substring($Toolchain.Length).TrimStart('\')): $($m.Value)" }
    })
Add-Result 'no traces of the build machine' ($traces.Count -eq 0) $(
    if ($traces.Count -eq 0) { "$($allFiles.Count) files checked" } else { "$($traces.Count) files, listed below" })
$traces | ForEach-Object { Write-Host "       $_" }

# gcc and ld search only the toolchain. /opt/mywc is the compiled-in prefix, a folder
# that doesn't exist on users' PCs.
$searched = @()
$sd = Invoke-Proc (Tool 'gcc.exe') @('-print-search-dirs')
foreach ($m in [regex]::Matches($sd.Output, '(?m)^(?:install: |programs: =|libraries: =)(.*?)\r?$')) { $searched += $m.Groups[1].Value -split ';' }
$inc = Invoke-Proc (Tool 'g++.exe') @('-E', '-v', 'hello.cpp', '-o', 'search.ii')
$searched += @([regex]::Matches($inc.Output, 'ignoring (?:nonexistent|duplicate) directory "([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
$list = [regex]::Match($inc.Output, '(?s)search starts here:(.*?)End of search list').Groups[1].Value
$searched += @($list -split '\r?\n' | Where-Object { $_ -match '^ ' } | ForEach-Object { $_.Trim() })
$ldScript = Invoke-Proc (Tool 'ld.exe') @('--verbose')
$searched += @([regex]::Matches($ldScript.Output, 'SEARCH_DIR\("=?([^"]+)"\)') | ForEach-Object { $_.Groups[1].Value })
$searched = @($searched | Where-Object { $_ } | ForEach-Object { if ($_ -like '/opt/mywc*') { $_ } else { [IO.Path]::GetFullPath($_) } } | Sort-Object -Unique)
$outside = @($searched | Where-Object { $_ -notlike '/opt/mywc*' -and $_ -notlike "$Toolchain\*" })
Add-Result 'gcc and ld search only the toolchain' ($outside.Count -eq 0 -and $searched.Count -ge 5) $(
    if ($outside.Count -eq 0) { "$($searched.Count) folders checked" } else { Format-List $outside })

# --- 3. UTF-8 manifest in every shipped exe ----------------------------------
# It lets the tools open paths with letters outside the Windows ANSI code page.
$noManifest = @($exes | Where-Object { -not (Test-HasText $_.FullName 'activeCodePage') } |
        ForEach-Object Name | Sort-Object -Unique)
Add-Result 'UTF-8 manifest in every shipped exe' ($noManifest.Count -eq 0) $(
    if ($noManifest.Count -eq 0) { "$($exes.Count) exes checked" } else { "missing: $($noManifest -join ', ')" })

# --- 3a. No libraries from the build PC --------------------------------------
# configure links MSYS2's libiconv and zstd in if it finds them. libiconv has to be our
# own (sources.txt), and only GCC and gdb have it. Each is recognised by a text it
# contains; MSYS2's libiconv has extra encodings, such as RISCOS-LATIN1.
$foreign = @($exes | ForEach-Object {
        if (Test-HasText $_.FullName 'RISCOS-LATIN1') { "$($_.Name): libiconv" }
        if (Test-HasText $_.FullName 'Dictionary mismatch') { "$($_.Name): zstd" }
    } | Sort-Object -Unique)
Add-Result 'no libiconv or zstd from the build PC' ($foreign.Count -eq 0) $(
    if ($foreign.Count -eq 0) { "$($exes.Count) exes checked" } else { $foreign -join ', ' })

# Programs that users build must not need libiconv, so libstdc++ can't use it.
$iconvFiles = @(Get-ChildItem $Toolchain -Recurse -File | Where-Object Name -match '^(lib)?(iconv|charset|localcharset)(-\d+)?\.(h|a|dll|exe)$' | ForEach-Object Name)
$iconvUsers = @(@('lib\libstdc++.a', 'bin\libstdc++-6.dll') | Where-Object { Test-HasText (Join-Path $Toolchain $_) 'libiconv' })
Add-Result 'users'' programs don''t need libiconv' ($iconvFiles.Count + $iconvUsers.Count -eq 0) $(
    if ($iconvFiles.Count + $iconvUsers.Count -eq 0) { 'libstdc++ checked' } else { "$iconvFiles $iconvUsers" })

# --- 3b. Static libraries without debug info ---------------------------------
$checked = @()
$withDebug = @()
foreach ($rel in @('lib\libstdc++.a', 'lib\gcc\x86_64-w64-mingw32\*\libgcc.a', 'x86_64-w64-mingw32\lib\libmingwex.a')) {
    $f = @(Get-ChildItem (Join-Path $Toolchain $rel) -File -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ($f.Count -eq 0) { $withDebug += "$rel missing"; continue }
    $h = Invoke-Proc (Tool 'objdump.exe') @('-h', $f[0].FullName)
    if ($h.Exit -ne 0 -or $h.Output.Contains('.debug_info')) { $withDebug += $f[0].Name }
    $checked += ('{0} {1:N1} MB' -f $f[0].Name, ($f[0].Length / 1MB))
}
Add-Result 'static libraries without debug info' ($withDebug.Count -eq 0) $(
    if ($withDebug.Count -eq 0) { $checked -join ', ' } else { "with debug info: $($withDebug -join ', ')" })

# --- 4. Programs -------------------------------------------------------------
Test-Program 'C static (long double, recursion)' 'gcc.exe' `
    @('-O2', '-static', '-D__USE_MINGW_ANSI_STDIO=1', 'hello.c', '-o', 'hello_c.exe') 'hello_c.exe' `
    @('long double: 1.500000', 'recursion: 100')
if (Test-Path (Join-Path $Work 'hello_c.exe')) {
    $imports = @(Get-Imports (Join-Path $Work 'hello_c.exe'))
    $sys = @($imports | Where-Object { -not (Test-SystemDll $_) })
    Add-Result 'C static exe needs only Windows 11 DLLs' ($sys.Count -eq 0) ($imports -join ', ')
    Add-Result 'default manifest in programs (longPathAware)' (Test-HasText (Join-Path $Work 'hello_c.exe') 'longPathAware') 'from default-manifest.o'
}

Test-Program 'C++ static (threads, exceptions, filesystem)' 'g++.exe' `
    @('-O2', '-static', 'hello.cpp', '-o', 'hello_cpp.exe') 'hello_cpp.exe' `
    @('threads: 10', 'exception: caught', 'filesystem: ok')

Test-Program 'C++ dynamic (runtime DLLs from bin)' 'g++.exe' `
    @('-O2', 'hello.cpp', '-o', 'hello_cpp_dyn.exe') 'hello_cpp_dyn.exe' `
    @('threads: 10', 'exception: caught')

# A source file from an old editor: 0x80 is the euro sign in Windows-1252. It has to become
# UTF-8, which is what the program prints.
$text = 'int printf(const char *, ...); int main(void) { for (const char *p = "EURO"; *p; p++) printf("%02X ", (unsigned char) *p); return 0; }'
[IO.File]::WriteAllBytes((Join-Path $Work 'cp1252.c'), [Text.Encoding]::GetEncoding(28591).GetBytes($text.Replace('EURO', [string] [char] 0x80)))
Test-Program 'source file in Windows-1252' 'gcc.exe' `
    @('-static', '-finput-charset=CP1252', 'cp1252.c', '-o', 'cp1252.exe') 'cp1252.exe' @('E2 82 AC')

# C23 is GCC's default for C. mingw-w64 14.0.0 hides these two names (patches/mingw-w64).
Set-Content (Join-Path $Work 'c23.c') -Encoding Ascii -Value @'
#include <stdio.h>
#include <stddef.h>
static int sign(int x) { switch (x > 0) { case 0: return -1; case 1: return 1; } unreachable(); }
int main(void) { nullptr_t none = nullptr; printf("c23: %d %d\n", sign(-5), none == nullptr); return 0; }
'@
Test-Program 'C23: nullptr_t and unreachable' 'gcc.exe' `
    @('-static', '-Wall', '-Werror', 'c23.c', '-o', 'c23.exe') 'c23.exe' @('c23: -1 1')

# The source of the module comes with the toolchain, and it was empty in our Linux build once.
Set-Content (Join-Path $Work 'import_std.cpp') -Encoding Ascii -Value @'
import std;
int main() { std::println("import std: {}", std::vector{1, 2, 3}); }
'@
Test-Program 'C++23: import std' 'g++.exe' `
    @('-std=c++23', '-fmodules', '-static', '-fsearch-include-path', 'bits/std.cc', 'import_std.cpp', '-o', 'import_std.exe', '-lstdc++exp') `
    'import_std.exe' @('import std: [1, 2, 3]')

# GCC's configure script doesn't look for it when GCC is built on Linux (patches/gcc/0004).
Set-Content (Join-Path $Work 'timespec.cpp') -Encoding Ascii -Value @'
#include <cstdio>
#include <ctime>
int main() {
    std::timespec t{};
    const int base = std::timespec_get(&t, TIME_UTC); // not inside printf: its arguments have no fixed order
    std::printf("base %d, %s", base, t.tv_sec > 1700000000 ? "now" : "old");
}
'@
Test-Program 'C++17: std::timespec_get' 'g++.exe' `
    @('-std=c++17', '-static', 'timespec.cpp', '-o', 'timespec.exe') 'timespec.exe' @('base 1, now')

Test-Program 'OpenMP' 'gcc.exe' `
    @('-O2', '-static', '-fopenmp', 'openmp.c', '-o', 'openmp.exe') 'openmp.exe' `
    @('openmp: 500500', 'threads available: yes')

# -fuse-linker-plugin makes gcc fail if liblto_plugin.dll is missing (without it,
# gcc silently falls back to LTO through collect2).
Test-Program 'LTO across two files (linker plugin)' 'gcc.exe' `
    @('-O2', '-flto', '-fuse-linker-plugin', '-static', 'lto_main.c', 'lto_add.c', '-o', 'lto.exe') 'lto.exe' `
    @('lto: 42')

# --- 5. Precompiled bits/stdc++.h -------------------------------------------
$header = @(Get-ChildItem (Join-Path $Toolchain 'include\c++') -Recurse -Filter 'stdc++.h' -File |
        Where-Object { $_.FullName -match '\\x86_64-w64-mingw32\\bits\\stdc\+\+\.h$' } | Select-Object -First 1)
if ($header.Count -eq 0) {
    Add-Result 'precompiled bits/stdc++.h' $false 'bits/stdc++.h not found under include\c++'
} else {
    $pchDir = Join-Path $Work 'pch\bits'
    New-Item -ItemType Directory -Force $pchDir | Out-Null
    $b = Invoke-Proc (Tool 'g++.exe') @('-O2', '-x', 'c++-header', $header[0].FullName, '-o', (Join-Path $pchDir 'stdc++.h.gch'))
    if ($b.Exit -ne 0) {
        Add-Result 'precompiled bits/stdc++.h' $false "building the PCH failed: $($b.Output.Trim())"
    } else {
        $c = Invoke-Proc (Tool 'g++.exe') @('-O2', '-H', '-Winvalid-pch', '-I', (Join-Path $Work 'pch'), 'pch.cpp', '-o', 'pch.exe')
        $used = $c.Output -match '(?m)^! .*stdc\+\+\.h\.gch'
        $r = Invoke-Proc (Join-Path $Work 'pch.exe')
        Add-Result 'precompiled bits/stdc++.h' ($c.Exit -eq 0 -and $used -and $r.Output.Contains('pch: 123')) `
            ("build {0} ms, compile with PCH {1} ms, used: {2}" -f $b.Ms, $c.Ms, $used)
    }
}

# --- 6. make -----------------------------------------------------------------
$m = Invoke-Proc (Tool 'mingw32-make.exe') @('-C', $Work, 'make_hello.exe')
if ($m.Exit -ne 0) {
    Add-Result 'mingw32-make builds a program' $false $m.Output.Trim()
} else {
    $r = Invoke-Proc (Join-Path $Work 'make_hello.exe')
    Add-Result 'mingw32-make builds a program' ($r.Output.Contains('long double: 1.500000')) ($r.Output.Trim() -replace '\r?\n', ' | ')
}

# --- 7. gdb ------------------------------------------------------------------
$g = Invoke-Proc (Tool 'gcc.exe') @('-g', '-O0', '-static', 'hello.c', '-o', 'hello_g.exe')
if ($g.Exit -ne 0) {
    Add-Result 'gdb stops at a breakpoint' $false "compile failed: $($g.Output.Trim())"
} else {
    $d = Invoke-Proc (Tool 'gdb.exe') @('-nx', '-batch', '-ex', 'break depth', '-ex', 'run', '-ex', 'bt 1', '-ex', 'info sharedlibrary', '-ex', 'kill', 'hello_g.exe')
    $stops = ($d.Output -split '\r?\n' | Where-Object { $_ -match '^#0|Breakpoint 1,' }) -join ' | '
    Add-Result 'gdb stops at a breakpoint' ($d.Output -match 'depth \(n=100\)') "$stops; $(Format-Exit $d.Exit)"
    # Needs expat in gdb. Without it, gdb knows no DLL and nothing inside one.
    $dlls = @($d.Output -split '\r?\n' | Where-Object { $_ -match '^0x.*\.dll$|XML' } | ForEach-Object { ($_ -split '[\\/]')[-1] })
    Add-Result 'gdb knows the DLLs of a program' ($dlls -contains 'ntdll.dll' -and $dlls -contains 'ucrtbase.dll') ($dlls -join ', ')
}

# gdb's own Python, with variables set that belong to another Python (PYTHONHOME alone
# stops a Python that reads it from starting). -nh: don't read the user's .gdbinit.
$env:PYTHONHOME = 'C:\no-such-python'
$env:PYTHONPATH = 'C:\no-such-python\lib'
$py = Invoke-Proc (Tool 'gdb.exe') @('-nh', '-batch', '-x', 'gdb_python.py')
Remove-Item Env:PYTHONHOME, Env:PYTHONPATH
$pyExpected = @('version: 3.14.', 'folders outside the toolchain: none', "modules that don't load: none",
    'sha256: ba7816bf8f01cfea', 'subprocess: works')
Add-Result 'gdb Python works and uses only the toolchain' ($py.Exit -eq 0 -and (Test-Contains $py.Output $pyExpected)) `
    ("{0} ms; {1}; {2}" -f $py.Ms, (Format-Exit $py.Exit), ($py.Output.Trim() -replace '\r?\n', ' | '))

$g = Invoke-Proc (Tool 'g++.exe') @('-g', '-O0', '-static', 'printers.cpp', '-o', 'printers.exe')
if ($g.Exit -ne 0) {
    Add-Result 'gdb shows C++ library values' $false "compile failed: $($g.Output.Trim())"
} else {
    $d = Invoke-Proc (Tool 'gdb.exe') @('-nh', '-batch', '-ex', 'break stop_here', '-ex', 'run', '-ex', 'up',
        '-ex', 'print word', '-ex', 'print numbers', '-ex', 'print ages', '-ex', 'print *owned', '-ex', 'kill', 'printers.exe')
    $shown = @('$1 = "hello"', '$2 = std::vector of length 3, capacity 3 = {1, 2, 3}',
        '$3 = std::map with 2 elements = {["one"] = 1, ["two"] = 2}', '$4 = 42')
    Add-Result 'gdb shows C++ library values' (Test-Contains $d.Output $shown) `
        ((@($d.Output -split '\r?\n' | Where-Object { $_ -match '^\$|rror' }) -join ' | ') + "; $(Format-Exit $d.Exit)")
}

# Text that isn't plain char needs libiconv in gdb, and so do breakpoints with a name.
$g = Invoke-Proc (Tool 'gcc.exe') @('-g', '-O0', '-static', 'text.c', '-o', 'text.exe')
if ($g.Exit -ne 0) {
    Add-Result 'gdb shows text of every width' $false "compile failed: $($g.Output.Trim())"
} else {
    $d = Invoke-Proc (Tool 'gdb.exe') @('-nh', '-batch', '-ex', 'break stop_here', '-ex', 'print wide', '-ex', 'print sixteen',
        '-ex', 'print thirtytwo', '-ex', 'python print(ascii(gdb.parse_and_eval("price").string()))', 'text.exe')
    $shown = @('L"wide text"', 'u"16-bit text"', 'U"32-bit text"', "'5 \u20ac'")
    Add-Result 'gdb shows text of every width' ((Test-Contains $d.Output $shown) -and $d.Output -notmatch 'warning|rror') `
        (($d.Output.Trim() -replace '\r?\n', ' | ') + "; $(Format-Exit $d.Exit)")
}

# --- 8. mingw-w64 tools ------------------------------------------------------
# gendef: lists a DLL's exports (the first step of making an import library).
if (Test-Tool 'gendef.exe' 'gendef lists the exports of a DLL') {
    $gd = Invoke-Proc (Tool 'gendef.exe') @('-', "$env:SystemRoot\System32\version.dll")
    $ok = ($gd.Exit -eq 0) -and $gd.Output.Contains('GetFileVersionInfoW')
    Add-Result 'gendef lists the exports of a DLL' $ok $(
        if ($ok) { 'version.dll: GetFileVersionInfoW found' } else { "exit $($gd.Exit): $($gd.Output.Trim())" })
}

# genidl: writes IDL for a type library (OLE Automation's stdole2.tlb).
if (Test-Tool 'genidl.exe' 'genidl writes IDL for a type library') {
    $gi = Invoke-Proc (Tool 'genidl.exe') @('-b', 'genidl_out', "$env:SystemRoot\System32\stdole2.tlb")
    $idl = @(Get-ChildItem $Work -Filter '*.idl' -File | Where-Object Name -ne 'widl_test.idl')
    $withLibrary = @($idl | Where-Object { (Get-Content $_.FullName -Raw).Contains('library') })
    $ok = ($gi.Exit -eq 0) -and ($withLibrary.Count -gt 0)
    Add-Result 'genidl writes IDL for a type library' $ok $(
        if ($ok) { "stdole2.tlb -> $(($idl | ForEach-Object Name) -join ', ')" } else { "exit $($gi.Exit): $($gi.Output.Trim())" })
}

# widl: compiles an .idl file that imports mingw-w64's unknwn.idl (found relative
# to widl.exe), then gcc compiles a program that uses the generated header.
if (Test-Tool 'widl.exe' 'widl compiles an .idl file') {
    $w = Invoke-Proc (Tool 'widl.exe') @('-h', '-o', 'widl_test.h', 'widl_test.idl')
    $hdr = Join-Path $Work 'widl_test.h'
    $ok = ($w.Exit -eq 0) -and (Test-Path $hdr)
    Add-Result 'widl compiles an .idl file' $ok $(if ($ok) { 'widl_test.h written' } else { "exit $($w.Exit): $($w.Output.Trim())" })
    if ($ok) {
        Test-Program 'program using the widl header' 'gcc.exe' `
            @('-O2', '-static', 'widl_test.c', '-o', 'widl_test.exe') 'widl_test.exe' @('widl: ok')
    }
}

# --- 9. License files ---------------------------------------------------------
# The GPL and LGPL require the license texts to ship with the binaries.
$lic = Join-Path $Toolchain 'share\licenses'
$missingLic = @()
foreach ($n in @('gcc', 'binutils', 'mingw-w64', 'gdb', 'make', 'gmp', 'mpfr', 'mpc', 'isl', 'libiconv', 'python')) {
    if (@(Get-ChildItem (Join-Path $lic $n) -File -ErrorAction SilentlyContinue).Count -eq 0) { $missingLic += $n }
}
foreach ($n in @('winpthreads_COPYING', 'gendef_COPYING', 'genidl_COPYING', 'widl_COPYING.LIB')) {
    if (-not (Test-Path (Join-Path $lic "mingw-w64\$n"))) { $missingLic += "mingw-w64\$n" }
}
Add-Result 'license files for every component' ($missingLic.Count -eq 0) $(
    if ($missingLic.Count -eq 0) { '11 components, plus winpthreads, gendef, genidl and widl' } else { "missing: $($missingLic -join ', ')" })

# --- 10. A folder with a space -----------------------------------------------
# As on a PC whose user name has a space: the toolchain's folder gets another name for a
# moment (patches/gcc/0002 and 0003). For windres, the .rc file and the -I folder have a
# space in their paths too (patches/binutils/0001).
$rcDir = Join-Path $Work 'my resources'
New-Item -ItemType Directory -Force (Join-Path $rcDir 'inc dir') | Out-Null
[IO.File]::WriteAllText((Join-Path $rcDir 'inc dir\value.h'), "#define VALUE 100`n")
[IO.File]::WriteAllText((Join-Path $rcDir 'text.rc'), "#include `"value.h`"`nVALUE RCDATA { `"text from a resource`" }`n")
$rcOut = Join-Path $rcDir 'text.o'
$spaced = Join-Path (Split-Path $Toolchain) 'my tools'
$old = @{}
try {
    Rename-Folder $Toolchain (Split-Path $spaced -Leaf)
    $bin = Join-Path $spaced 'bin'
    Test-Program 'folder with a space: gcc' 'gcc.exe' `
        @('-static', 'hello.c', '-o', 'space_c.exe') 'space_c.exe' @('recursion: 100')
    Test-Program 'folder with a space: g++' 'g++.exe' `
        @('-static', 'hello.cpp', '-o', 'space_cpp.exe') 'space_cpp.exe' @('exception: caught')
    $rc = Invoke-Proc (Tool 'windres.exe') @('-I', (Join-Path $rcDir 'inc dir'), (Join-Path $rcDir 'text.rc'), '-o', $rcOut)
    $ok = ($rc.Exit -eq 0) -and (Test-Path $rcOut) -and (Test-HasText $rcOut 'text from a resource')
    Add-Result 'folder with a space: windres' $ok $(
        if ($ok) { 'the resource is in the object file' } else { "$(Format-Exit $rc.Exit): $($rc.Output.Trim())" })

    # With -flto=auto, GCC writes a makefile and starts make if it is on PATH
    # (patches/gcc/0003). CMake uses this option. Without make, GCC gives a warning. An
    # apostrophe is a special character in a makefile's commands, and a user name can have one.
    $old = @{ PATH = $env:PATH; TMP = $env:TMP; TEMP = $env:TEMP }
    $env:TMP = $env:TEMP = (New-Item -ItemType Directory -Force (Join-Path $Work "o'brien temp")).FullName
    $makeDir = (New-Item -ItemType Directory -Force (Join-Path $Work 'my make')).FullName
    Copy-Item (Tool 'mingw32-make.exe') (Join-Path $makeDir 'make.exe')
    $env:PATH = "$makeDir;$env:PATH"
    $c = Invoke-Proc (Tool 'gcc.exe') @('-O2', '-flto=auto', '-flto-partition=1to1', '-fno-inline', '-fno-ipa-cp', '-static',
        'lto_main.c', 'lto_add.c', '-o', 'space_lto.exe')
    $r = if ($c.Exit -eq 0) { Invoke-Proc (Join-Path $Work 'space_lto.exe') } else { $c }
    Add-Result 'folder with a space: LTO with make' ($r.Output.Contains('lto: 42') -and -not $c.Output.Trim()) `
        "gcc: $(Format-Exit $c.Exit) $($c.Output.Trim()); program: $($r.Output.Trim())"
} catch {
    Add-Result 'folder with a space' $false "$_"
} finally {
    foreach ($name in $old.Keys) { Set-Item "Env:$name" $old[$name] }
    if (-not (Test-Path -LiteralPath $Toolchain)) {
        try { Rename-Folder $spaced (Split-Path $Toolchain -Leaf) } catch { Add-Result 'folder with a space: old name again' $false "$_" }
    }
    $bin = Join-Path $Toolchain 'bin'
}

# --- Report ------------------------------------------------------------------
$failed = @($results | Where-Object { -not $_.Pass })
Write-Host ''
Write-Host ("{0} tests, {1} failed" -f $results.Count, $failed.Count)

if ($Summary) {
    $lines = @('## Toolchain tests', '', "Toolchain: ``$Toolchain``", '', '| Test | Result | Detail |', '|---|---|---|')
    foreach ($r in $results) {
        $mark = if ($r.Pass) { 'pass' } else { '**FAIL**' }
        $lines += "| $($r.Test) | $mark | $($r.Detail -replace '\|', '/') |"
    }
    $lines += '', "``$cfg``"
    Add-Content -Path $Summary -Value $lines -Encoding UTF8
}

if ($failed.Count -gt 0) { exit 1 }
