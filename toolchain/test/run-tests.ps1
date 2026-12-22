<#
.SYNOPSIS
  Tests a finished toolchain folder (the one that holds bin\gcc.exe).

.DESCRIPTION
  Checks the tool versions, that the shipped exes need no DLLs besides Windows'
  own, all carry the UTF-8 manifest and contain no libraries from the build PC,
  that the static libraries have no debug info, and compiles and runs small C and
  C++ programs (static and dynamic linking, threads, exceptions, OpenMP, LTO,
  precompiled headers, make and gdb).
  Also tries mingw-w64's tools (gendef, genidl, widl) and checks that every
  component's license files are there.

  Works in Windows PowerShell 5.1 and PowerShell 7. Exits with 1 if a test fails.

.EXAMPLE
  .\run-tests.ps1 -Toolchain C:\t\mingw64 -Work C:\t\test-work
#>
param(
    [Parameter(Mandatory = $true)] [string] $Toolchain,
    [Parameter(Mandatory = $true)] [string] $Work,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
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

# Only this toolchain and Windows itself on PATH (CI runners have other GCCs).
$env:PATH = "$bin;$env:SystemRoot\System32;$env:SystemRoot"
$env:TMP = $tmp
$env:TEMP = $tmp

$results = New-Object System.Collections.Generic.List[object]

function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    $results.Add([pscustomobject]@{ Test = $Name; Pass = $Pass; Detail = $Detail })
    $mark = if ($Pass) { 'PASS' } else { 'FAIL' }
    Write-Host ("[{0}] {1}: {2}" -f $mark, $Name, $Detail)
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

# True for a DLL that Windows provides: a file in System32, or an API set name.
function Test-SystemDll([string] $Dll) {
    if ($Dll -like 'api-ms-win-*' -or $Dll -like 'ext-ms-*') { return $true }
    return Test-Path (Join-Path "$env:SystemRoot\System32" $Dll)
}

function Test-HasText([string] $File, [string] $Text) {
    $bytes = [IO.File]::ReadAllBytes($File)
    return [Text.Encoding]::ASCII.GetString($bytes).Contains($Text)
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

# --- 2. The shipped exes need only Windows' own DLLs -------------------------
$exes = @(Get-ChildItem (Join-Path $Toolchain 'bin'), (Join-Path $Toolchain 'libexec') -Recurse -Filter '*.exe' -File)
$notSystem = @{}
foreach ($f in $exes) {
    foreach ($dll in Get-Imports $f.FullName) {
        if (-not (Test-SystemDll $dll)) {
            $notSystem["$($f.Name) -> $dll"] = $true
        }
    }
}
Add-Result 'shipped exes need only Windows DLLs' ($notSystem.Count -eq 0) $(
    if ($notSystem.Count -eq 0) { "$($exes.Count) exes checked" } else { ($notSystem.Keys | Sort-Object) -join ', ' })

# --- 3. UTF-8 manifest in every shipped exe ----------------------------------
# It lets the tools open paths with letters outside the Windows ANSI code page.
$noManifest = @($exes | Where-Object { -not (Test-HasText $_.FullName 'activeCodePage') } |
        ForEach-Object Name | Sort-Object -Unique)
Add-Result 'UTF-8 manifest in every shipped exe' ($noManifest.Count -eq 0) $(
    if ($noManifest.Count -eq 0) { "$($exes.Count) exes checked" } else { "missing: $($noManifest -join ', ')" })

# --- 3a. No libraries from the build PC --------------------------------------
# configure links MSYS2's libiconv and zstd in if it finds them, and we ship no
# license texts for them. Each is recognised by a text it contains.
$foreign = @($exes | ForEach-Object {
        if (Test-HasText $_.FullName 'MACCROATIAN') { "$($_.Name): libiconv" }
        if (Test-HasText $_.FullName 'Dictionary mismatch') { "$($_.Name): zstd" }
    } | Sort-Object -Unique)
Add-Result 'no libiconv or zstd from the build PC' ($foreign.Count -eq 0) $(
    if ($foreign.Count -eq 0) { "$($exes.Count) exes checked" } else { $foreign -join ', ' })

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
    Add-Result 'C static exe needs only Windows DLLs' ($sys.Count -eq 0) ($imports -join ', ')
    Add-Result 'default manifest in programs (longPathAware)' (Test-HasText (Join-Path $Work 'hello_c.exe') 'longPathAware') 'from default-manifest.o'
}

Test-Program 'C++ static (threads, exceptions, filesystem)' 'g++.exe' `
    @('-O2', '-static', 'hello.cpp', '-o', 'hello_cpp.exe') 'hello_cpp.exe' `
    @('threads: 10', 'exception: caught', 'filesystem: ok')

Test-Program 'C++ dynamic (runtime DLLs from bin)' 'g++.exe' `
    @('-O2', 'hello.cpp', '-o', 'hello_cpp_dyn.exe') 'hello_cpp_dyn.exe' `
    @('threads: 10', 'exception: caught')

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
    $d = Invoke-Proc (Tool 'gdb.exe') @('-nx', '-batch', '-ex', 'break depth', '-ex', 'run', '-ex', 'bt 1', '-ex', 'kill', 'hello_g.exe')
    $stops = ($d.Output -split '\r?\n' | Where-Object { $_ -match '^#0|Breakpoint 1,' }) -join ' | '
    Add-Result 'gdb stops at a breakpoint' ($d.Output -match 'depth \(n=100\)') "$stops; $(Format-Exit $d.Exit)"
}
$py = Invoke-Proc (Tool 'gdb.exe') @('-nx', '-batch', '-ex', 'python print("python ok")')
Write-Host ("gdb Python (expected missing for now): {0}" -f ($py.Output.Trim() -replace '\r?\n', ' | '))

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
foreach ($n in @('gcc', 'binutils', 'mingw-w64', 'gdb', 'make', 'gmp', 'mpfr', 'mpc', 'isl')) {
    if (@(Get-ChildItem (Join-Path $lic $n) -File -ErrorAction SilentlyContinue).Count -eq 0) { $missingLic += $n }
}
foreach ($n in @('winpthreads_COPYING', 'gendef_COPYING', 'genidl_COPYING', 'widl_COPYING.LIB')) {
    if (-not (Test-Path (Join-Path $lic "mingw-w64\$n"))) { $missingLic += "mingw-w64\$n" }
}
Add-Result 'license files for every component' ($missingLic.Count -eq 0) $(
    if ($missingLic.Count -eq 0) { '9 components, plus winpthreads, gendef, genidl and widl' } else { "missing: $($missingLic -join ', ')" })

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
    $lines += '', "gdb Python: $($py.Output.Trim() -replace '\r?\n', ' ')", '', "``$cfg``"
    Add-Content -Path $Summary -Value $lines -Encoding UTF8
}

if ($failed.Count -gt 0) { exit 1 }
