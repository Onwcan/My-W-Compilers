<#
.SYNOPSIS
  Tests mywc's commands for projects: new, build, test, run, watch and tools.

.DESCRIPTION
  Lets mywc download the official CMake and Ninja (54 MB, into the Work folder), makes a
  project from every template, and builds, tests, changes and moves them, in folders with
  spaces and non-English letters. Changes nothing outside of the Work folder. No window opens.
  Works in Windows PowerShell 5.1 and PowerShell 7. Exits with 1 if a test fails.

.PARAMETER Install
  The My_W_Compilers folder from the zip.

.PARAMETER Work
  Gets the projects.

.PARAMETER PackageFamily
  For the installed Store package, as in run-tests.ps1.

.PARAMETER Tools
  Only with PackageFamily, as in run-tests.ps1.

.PARAMETER Summary
  A Markdown file for the results. Default: the summary of the GitHub Actions run, if any.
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
$bin = if ($PackageFamily) { "$env:LOCALAPPDATA\Microsoft\WindowsApps" } else { Join-Path $Install 'bin' }
# Turkish, Greek, Chinese, and an emoji. As character codes, so that this file stays ASCII.
$letters = -join [char[]] (0x11F, 0x131, 0x3A9, 0x6D4B, 0xD83D, 0xDE00)
$Work = (New-Item -ItemType Directory -Force (Join-Path $Work "projects $letters $(Get-Date -Format 'HHmmss')")).FullName
$appData = (New-Item -ItemType Directory "$Work\app data").FullName
$downloads = Join-Path $appData $(if ($PackageFamily) { "Packages\$PackageFamily\LocalCache\My_W_Compilers\tools" } else { 'My_W_Compilers\tools' })

# Only mywc and Windows on PATH: no other compiler, CMake or Ninja.
$env:PATH = "$bin;$env:SystemRoot\System32;$env:SystemRoot"
$env:LOCALAPPDATA = $appData
$plainTmp = $env:TMP
$env:TMP = $env:TEMP = (New-Item -ItemType Directory "$Work\o'brien tmp").FullName
foreach ($name in 'CPATH', 'LIBRARY_PATH', 'CFLAGS', 'CXXFLAGS', 'LDFLAGS', 'CMAKE_GENERATOR', 'CMAKE_BUILD_TYPE') {
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
}

$results = New-Object System.Collections.Generic.List[object]
function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    $Detail = ($Detail -replace '\x1b\[[0-9;]*[mK]' -replace '\s+', ' ').Trim()
    # The end of a build's output says more than its start. A failure needs more of it: the
    # first message, which has the reason, is often far from the end.
    $end = if ($Pass) { 450 } else { 4000 }
    if ($Detail.Length -gt $end + 150) { $Detail = $Detail.Substring(0, 150) + ' ... ' + $Detail.Substring($Detail.Length - $end) }
    $results.Add([pscustomobject]@{ Test = $Name; Pass = $Pass; Detail = $Detail })
    Write-Host ('[{0}] {1}: {2}' -f $(if ($Pass) { 'PASS' } else { 'FAIL' }), $Name, $Detail)
}

# An error in this script is a failed test too, and the others still run.
trap {
    Add-Result "line $($_.InvocationInfo.ScriptLineNumber) of this script" $false "$_"
    continue
}

# Quotes one argument the way Windows programs read it.
function ConvertTo-Arg([string] $a) {
    if ($a -ne '' -and $a -notmatch '[\s"]') { return $a }
    return '"' + (($a -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

# Runs mywc in a folder below $Work. Ends it after two minutes: nothing here takes that long,
# unless a dialog waits for somebody.
function Invoke-Mywc([string] $Folder, [string[]] $Arguments, [string] $Command = 'mywc') {
    $psi = New-Object System.Diagnostics.ProcessStartInfo "$bin\$Command.exe"
    $psi.Arguments = ($Arguments | ForEach-Object { ConvertTo-Arg $_ }) -join ' '
    $psi.WorkingDirectory = Join-Path $Work $Folder
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $psi.RedirectStandardOutput = $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $psi.StandardErrorEncoding = New-Object Text.UTF8Encoding $false
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $p = [Diagnostics.Process]::Start($psi)
    $p.StandardInput.Close()
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    $late = ''
    if (-not $p.WaitForExit(120000)) {
        $late = ', ENDED BY THE TEST'
        & "$env:SystemRoot\System32\taskkill.exe" /f /t /pid $p.Id | Out-Null
    }
    $p.WaitForExit()
    [pscustomobject]@{ Exit = $p.ExitCode; Out = $out.Result; Err = $err.Result
        Show = "exit $($p.ExitCode), $($clock.ElapsedMilliseconds) ms$($late): $($out.Result) $($err.Result)" }
}

# Passes if the exit code fits, the output has all of $Has, and nothing of $HasNot.
function Test-Mywc([string] $Name, [string] $Folder, [string[]] $Arguments, [int] $Exit, [string[]] $Has = @(), [string[]] $HasNot = @()) {
    $r = Invoke-Mywc $Folder $Arguments
    $text = $r.Out + $r.Err
    $wrong = @($Has | Where-Object { -not $text.Contains($_) } | ForEach-Object { "missing: $_" }) +
        @($HasNot | Where-Object { $text.Contains($_) } | ForEach-Object { "not expected: $_" })
    Add-Result $Name ($r.Exit -eq $Exit -and $wrong.Count -eq 0) "$(if ($wrong) { "$($wrong -join '; ') ### " })$($r.Show)"
}

function Set-File([string] $File, [string] $Text) {
    $path = Join-Path $Work $File
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    [IO.File]::WriteAllText($path, $Text)
}
function Edit-File([string] $File, [string] $Old, [string] $New) {
    $text = [IO.File]::ReadAllText((Join-Path $Work $File))
    if (-not $text.Contains($Old)) { throw "$File has no '$Old'" }
    Set-File $File $text.Replace($Old, $New)
}
# The contents of all files of a project, apart from what was built.
function Get-State([string] $Folder) {
    $all = Get-ChildItem -LiteralPath (Join-Path $Work $Folder) -Recurse -File -Force | Where-Object { $_.FullName -notmatch '\\out\\' }
    ($all | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName).Hash)" }) -join "`n"
}

$pc = "$((Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()), Windows $([Environment]::OSVersion.Version)"
Write-Host "PC: $pc"

# --- CMake and Ninja ------------------------------------------------------------
$r = Invoke-Mywc '.' @('new', 'first')
Test-Mywc 'without CMake: says how to get it' 'first' @('run') 1 @('CMake (3.25 or newer) and Ninja (1.11 or newer)', 'mywc tools install')
$before = Get-State 'first'
$server = New-Item -ItemType Directory "$Work\server"
[IO.File]::WriteAllText("$server\setup.exe", 'not the right file')
$options = "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\update-server.ps1`" -Folder `"$server`""
$psi = New-Object System.Diagnostics.ProcessStartInfo "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe", $options
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$p = [Diagnostics.Process]::Start($psi)
try {
    for ($i = 0; $i -lt 300 -and -not (Test-Path -LiteralPath "$server\port.txt"); $i++) { Start-Sleep -Milliseconds 100 }
    $env:MYWC_TEST_SERVER = [IO.File]::ReadAllText("$server\port.txt")
    Test-Mywc 'tools: a wrong file is refused' '.' @('tools', 'install') 1 @('SHA-256')
    $env:MYWC_TEST_SERVER = '9'
    Test-Mywc 'tools: no connection' '.' @('tools', 'install') 1 @('nothing was changed')
} finally {
    Remove-Item Env:MYWC_TEST_SERVER -ErrorAction SilentlyContinue
    if (-not $p.HasExited) { $p.Kill() }
}
$left = @(Get-ChildItem -LiteralPath $downloads -Force -ErrorAction SilentlyContinue)
Add-Result 'tools: nothing is left of them' ($left.Count -eq 0) "left: $($left -join ', ')"

# A server that never answers, so the download goes on until this script ends it. The
# installer can start "mywc doctor" next to a download too.
$silent = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
$silent.Start()
$psi = New-Object System.Diagnostics.ProcessStartInfo "$bin\mywc.exe", 'tools install'
$psi.WorkingDirectory = $Work
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$psi.EnvironmentVariables['MYWC_TEST_SERVER'] = "$($silent.LocalEndpoint.Port)"
$p = [Diagnostics.Process]::Start($psi)
try {
    for ($i = 0; $i -lt 100 -and -not $silent.Pending(); $i++) { Start-Sleep -Milliseconds 100 }
    Test-Mywc 'tools: another window downloads them' '.' @('tools') 0 @('is downloading CMake and Ninja right now') @("doesn't have")
} finally {
    if (-not $p.HasExited) { & "$env:SystemRoot\System32\taskkill.exe" /f /t /pid $p.Id | Out-Null }
    $p.WaitForExit()
    $silent.Stop()
}
Test-Mywc 'tools: that download was interrupted' '.' @('tools') 0 @("doesn't have CMake", 'mywc tools install') @('right now')
Test-Mywc 'tools install' '.' @('tools', 'install') 0 @('are ready')
Test-Mywc 'tools: shows them' '.' @('tools') 0 @("$downloads\cmake-", "$downloads\ninja-")
Test-Mywc 'tools install again: nothing to do' '.' @('tools', 'install') 0 @('are ready') @('Downloading')
$programs = @(Get-ChildItem -LiteralPath $downloads -Recurse -Filter *.exe)
$signer = @($programs | Where-Object { $_.Name -like 'c*' } | ForEach-Object { $s = Get-AuthenticodeSignature -LiteralPath $_.FullName; "$($_.Name): $($s.Status), $($s.SignerCertificate.Subject)" })
Add-Result 'tools: CMake has the signature of its makers' (@($signer -match 'Valid, .*Kitware').Count -eq 2) ($signer -join '; ')
$marks = @($programs | Where-Object { Get-Content -LiteralPath $_.FullName -Stream Zone.Identifier -ErrorAction SilentlyContinue })
Add-Result 'tools: Windows knows that they are downloads' ($programs.Count -eq 3 -and $marks.Count -eq 3) "$($marks.Count) of $($programs -join ', ')"

# --- The templates --------------------------------------------------------------
if (-not $PackageFamily) { $tools = Join-Path $Install 'toolchain\bin' }
$objdump = Join-Path $tools 'objdump.exe'
$i = 0
foreach ($kind in 'c-console', 'cpp-console', 'c-static-lib', 'cpp-static-lib') {
    $name = @('hello', 'my app', "game $letters", "$letters lib")[$i++]
    Test-Mywc "$($kind): new" '.' @('new', $name, '--template', $kind) 0 @('mywc run')
    $state = Get-State $name
    Test-Mywc "$($kind): run" $name @('run', '--', 'Ada') 0 @('Hello, Ada!', 'Linking') @('warning')
    $r = Invoke-Mywc $name @('run', '--', $letters)
    Add-Result "$($kind): the second time, only its output" ($r.Exit -eq 0 -and $r.Out.Trim() -ceq "Hello, $letters!" -and -not $r.Err) $r.Show
    Test-Mywc "$($kind): test" $name @('test') 0 @('100% tests passed') @('warning')
    Test-Mywc "$($kind): build a release" $name @('build', '--config', 'release') 0 @('Built: out\mywc\release\') @('warning')
    Test-Mywc "$($kind): build it again" $name @('build', '--config', 'release') 0 @('no work to do')
    Add-Result "$($kind): no file of the project changed" ((Get-State $name) -ceq $state) (@(Get-ChildItem -LiteralPath "$Work\$name" -Force) -join ', ')
    # objdump doesn't know every letter in a path, so it gets a copy.
    $dlls = @()
    $exe = Get-ChildItem -LiteralPath "$Work\$name\out\mywc\release" -Filter *.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($exe) {
        Copy-Item -LiteralPath $exe.FullName "$env:TEMP\look.exe" -Force
        Push-Location -LiteralPath $env:TEMP
        try { $dlls = @(& $objdump -p look.exe | Select-String 'DLL Name: (\S+)' | ForEach-Object { $_.Matches[0].Groups[1].Value }) } finally { Pop-Location }
    }
    $foreign = @($dlls | Where-Object { $_ -notmatch '^(api-ms-win-.*|kernel32|user32|advapi32)\.dll$' })
    Add-Result "$($kind): needs only Windows" ($dlls.Count -gt 0 -and $foreign.Count -eq 0) "$exe needs $($dlls -join ', ')"
}
Test-Mywc 'new: a folder that is there already' '.' @('new', 'hello') 1 @('changed nothing')
Test-Mywc 'new: a name that Windows keeps' '.' @('new', 'aux.txt') 1 @('Windows keeps this name')
$r = Invoke-Mywc '.' @('new', 'plus') 'mywcpp'
Add-Result 'mywcpp new: C++' ($r.Exit -eq 0 -and (Test-Path -LiteralPath "$Work\plus\src\main.cpp")) $r.Show
Add-Result 'a refused run changes nothing' ((Get-State 'first') -ceq $before) (@(Get-ChildItem -LiteralPath "$Work\first" -Force) -join ', ')

# --- Changes ----------------------------------------------------------------------
$main = 'CMakeFiles/my_app.dir/src/main.cpp.obj'
Edit-File 'my app\src\main.cpp' 'int main' "// changed`nint main"
Test-Mywc 'a changed file: only that one' 'my app' @('build') 0 @($main, '[2/2]')
# An editor reads how the files are compiled, and asks the compiler that is named there for its
# headers. In the Store version, others can't start gcc.
$commands = @([IO.File]::ReadAllText("$Work\my app\out\mywc\debug\compile_commands.json") | ConvertFrom-Json | ForEach-Object { $_ })
$named = @($commands | ForEach-Object { if ($_.command -match '^"([^"]+)"|^(\S+)') { "$($Matches[1])$($Matches[2])" } } | Select-Object -Unique)
$text = if ($named.Count -eq 1 -and [IO.File]::Exists($named[0])) { & $named[0] -xc++ -E -dM nul }
Add-Result 'editors can start the compiler of a project' ($commands.Count -gt 2 -and "$text".Contains('#define __cplusplus ')) "$($commands.Count) files, compiler: $($named -join ', ')"
Edit-File 'my app\src\greeting.hpp' '#pragma once' "#pragma once`n// changed"
Test-Mywc 'a changed header: everything that uses it' 'my app' @('build') 0 @($main, 'src/greeting.cpp.obj', 'tests/greeting_test.cpp.obj', '[6/6]')
Edit-File 'my app\src\greeting.cpp' 'Hello' 'Hi'
Test-Mywc 'a failing test' 'my app' @('test') 8 @('got "Hi, Ada!", expected "Hello, Ada!"', '1 tests failed')
Edit-File 'my app\src\greeting.cpp' 'return std' 'return nothing; return std'
Test-Mywc 'an error: no old program runs' 'my app' @('run') 1 @("'nothing' was not declared", "isn't built") @('Hi, world')
Edit-File 'my app\src\greeting.cpp' 'return nothing; return std' 'extern int missing(); if (missing()) return ""; return std'
Test-Mywc 'a function that is missing' 'my app' @('build') 1 @('missing()', 'linking them failed')
Edit-File 'my app\src\greeting.cpp' 'extern int missing(); if (missing()) return ""; ' ''
Edit-File 'my app\CMakeLists.txt' 'enable_testing()' "message(FATAL_ERROR `"wrong on purpose`")`nenable_testing()"
Test-Mywc 'an error in CMakeLists.txt' 'my app' @('build') 1 @('wrong on purpose', "CMake can't set up")
Edit-File 'my app\CMakeLists.txt' 'FATAL_ERROR "wrong' 'WARNING "strange'
Test-Mywc 'a warning in CMakeLists.txt' 'my app' @('run') 0 @('strange on purpose', 'Hi, world!')
Edit-File 'my app\CMakeLists.txt' 'message(WARNING "strange on purpose")' ''
$moved = "moved $letters"
# A virus scanner can hold a new file for a moment, so this tries again for a while.
for ($i = 1; Test-Path -LiteralPath "$Work\my app"; $i++) {
    try { Rename-Item -LiteralPath "$Work\my app" $moved } catch { if ($i -eq 100) { throw }; Start-Sleep -Milliseconds 100 }
}
Test-Mywc 'moved to another folder' $moved @('run') 0 @('setting up', 'Hi, world!')
$old = @(foreach ($f in 'CMakeCache.txt', 'build.ninja', 'compile_commands.json') { if ([IO.File]::ReadAllText("$Work\$moved\out\mywc\debug\$f").Contains('/my app/')) { $f } })
Add-Result 'moved: nothing names the old folder' ($old.Count -eq 0) "it is in: $($old -join ', ')"
Test-Mywc 'a setting for CMake, and the stack' $moved @('build', '-DMY_SETTING=a b', '--mywc-stack=8M') 0 @('setting up')
Test-Mywc 'settings stay' $moved @('build') 0 @('no work to do')
$cache = [IO.File]::ReadAllText("$Work\$moved\out\mywc\debug\CMakeCache.txt")
Add-Result 'settings: CMake has them' ($cache -match '(?m)^MY_SETTING:\w+=a b' -and $cache -match '(?m)^MYWC_STACK:\w+=8388608') "$([regex]::Matches($cache, '(?m)^(MY_|MYWC_).*') -join '; ')"
Test-Mywc 'clean' $moved @('build', '--clean') 0 @('setting up', '[6/6]')
Set-File "$moved\out\mywc\mine\note.txt" 'mine'
Edit-File "$moved\CMakePresets.json" '"name": "release"' '"name": "mine"'
Test-Mywc 'a folder of somebody else stays' $moved @('build', '--config', 'mine', '--clean') 1 @("isn't from mywc")
Remove-Item -LiteralPath "$Work\$moved\out\mywc\mine" -Recurse
Test-Mywc 'a preset of the project' $moved @('build', '--config', 'mine') 0 @('Built: out\mywc\mine\')
$env:NINJA_STATUS = '<%f> '; $env:CMAKE_GENERATOR = 'Visual Studio 17 2022'; $env:CMAKE_GENERATOR_PLATFORM = 'x64'; $env:CC = 'cl.exe'
try { Test-Mywc 'variables for other tools' $moved @('run', '--clean') 0 @('Hi, world!') } finally { Remove-Item Env:NINJA_STATUS, Env:CMAKE_GENERATOR, Env:CMAKE_GENERATOR_PLATFORM, Env:CC }

# --- A bigger project: folders, resources, DLLs, several programs ----------------------
Set-File 'big one\CMakeLists.txt' @'
cmake_minimum_required(VERSION 3.25)
project(big LANGUAGES C CXX RC)
add_subdirectory(parts)
add_executable(app app.cpp "the info.rc")
target_link_libraries(app parts)
add_executable(fast fast.c)
'@
Set-File 'big one\the info.rc' "1 VERSIONINFO`nBEGIN`n BLOCK `"StringFileInfo`"`n BEGIN`n  BLOCK `"040904b0`"`n  BEGIN`n   VALUE `"ProductName`", `"big project`"`n   VALUE `"FileVersion`", `"1.2`"`n  END`n END`n BLOCK `"VarFileInfo`"`n BEGIN`n  VALUE `"Translation`", 0x409, 1200`n END`nEND`n"
Set-File 'big one\parts\CMakeLists.txt' "add_library(parts SHARED parts.cpp)`ntarget_include_directories(parts PUBLIC .)`n"
Set-File 'big one\parts\parts.h' "void fail();`n"
Set-File 'big one\parts\parts.cpp' "#include `"parts.h`"`n#include <stdexcept>`nvoid fail() { throw std::runtime_error(`"from the DLL`"); }`n"
Set-File 'big one\app.cpp' "#include `"parts.h`"`n#include <iostream>`nint main() { try { fail(); } catch (const std::exception &e) { std::cout << `"caught: `" << e.what() << std::endl; return 4; } }`n"
Set-File 'big one\fast.c' "#include <stdio.h>`nint main(void) { puts(`"fast`"); return 5; }`n"
Test-Mywc 'several programs: asks for one' 'big one' @('run') 1 @('app, fast', '--target')
Test-Mywc 'a C++ exception from a DLL' 'big one' @('run', '--target', 'app', '--mywc-dynamic') 4 @('caught: from the DLL', 'copied libstdc++-6.dll')
Test-Mywc 'the other program' 'big one' @('run', '--target', 'fast') 5 @('fast')
$info = (Get-Item -LiteralPath "$Work\big one\out\mywc\debug\app.exe").VersionInfo.ProductName
Add-Result 'a resource file' ($info -ceq 'big project') "ProductName: $info"
Test-Mywc 'a project without tests' 'big one' @('test') 1 @('has no tests', 'add_test')
Test-Mywc 'a program that is missing' 'big one' @('run', '--target', 'nothing') 1 @('It has: app, fast')
# Windows would show a dialog for this and wait. mywc turns that off.
Add-Content -LiteralPath "$Work\big one\CMakeLists.txt" "`nadd_custom_command(TARGET app POST_BUILD COMMAND `${CMAKE_COMMAND} -E rm `$<TARGET_FILE:parts>)`nenable_testing()`nadd_test(NAME app COMMAND app)"
Test-Mywc 'a test that lacks a DLL ends at once' 'big one' @('test') 8 @('1 tests failed', '0xc0000135') @('ENDED BY THE TEST')

# GCC does this in several parts and starts make for them (toolchain/patches/gcc/0003).
# Without make, it says "using serial compilation".
Set-File 'o''brien\CMakeLists.txt' @'
cmake_minimum_required(VERSION 3.25)
project(lto LANGUAGES C CXX)
include(CheckIPOSupported)
check_ipo_supported(RESULT works OUTPUT why)
if(NOT works)
  message(WARNING "It doesn't work: ${why}")
endif()
add_library(parts STATIC one.c two.c)
add_executable(lto main.cpp)
target_link_libraries(lto parts)
set_target_properties(lto parts PROPERTIES INTERPROCEDURAL_OPTIMIZATION ON)
target_link_options(lto PRIVATE -flto-partition=1to1 -fno-inline -fno-ipa-cp)
'@
Set-File 'o''brien\one.c' "int one(int x) { return x + 1; }`n"
Set-File 'o''brien\two.c' "int two(int x) { return x * 2; }`n"
Set-File 'o''brien\main.cpp' "#include <iostream>`nextern `"C`" int one(int), two(int);`nint main(int argc, char **) { std::cout << `"result `" << one(argc) + two(argc) << std::endl; return 5; }`n"
Test-Mywc 'link-time optimization' 'o''brien' @('run') 5 @('result 4') @("It doesn't work", 'serial compilation', 'warning')

# g++ needs another library for these, which resources\mywc.cmake adds.
Set-File 'modern\CMakeLists.txt' @'
cmake_minimum_required(VERSION 3.25)
project(modern CXX)
set(CMAKE_CXX_STANDARD 23)
add_executable(modern main.cpp)
'@
Set-File 'modern\main.cpp' "#include <atomic>`n#include <print>`n#include <stacktrace>`nstruct two { long long a, b; };`nint main() { std::atomic<two> both(two{1, 2}); std::println(`"{} {} {}`", `"modern`", std::stacktrace::current().size() > 0, both.load().b); }`n"
Test-Mywc 'C++23: println, stacktrace and atomics of 16 bytes' 'modern' @('run') 0 @('modern true 2')

New-Item -ItemType Directory "$Work\empty" | Out-Null
Test-Mywc 'no project here' 'empty' @('build') 1 @('there is no CMakeLists.txt', 'mywc new hello')
Test-Mywc 'a project in another folder' 'empty' @('run', '--project', '..\hello') 0 @('Hello, world!')
Set-File 'hello\single.c' "#include <stdio.h>`nint main(void) { puts(`"single`"); return 0; }`n"
Test-Mywc 'a single file next to a project' 'hello' @('run', 'single.c') 0 @('single') @('Hello')
Test-Mywc 'settings for VS Code' $moved @('init', 'vscode') 0 @('mywc: test')
$launch = [IO.File]::ReadAllText("$Work\$moved\.vscode\launch.json")
Add-Result 'settings for VS Code: both programs' ($launch.Contains('/out/mywc/debug/my_app.exe"') -and $launch.Contains('/out/mywc/debug/my_app_test.exe"') -and -not $launch.Contains($Work)) "$([regex]::Matches($launch, '"program".*') -join '; ')"

# What README.md says about clangd. GitHub's PCs have it. It starts g++ itself, which Windows
# doesn't allow in a Store package.
$clangd = "$env:ProgramFiles\LLVM\bin\clangd.exe"
if (-not $PackageFamily -and (Test-Path $clangd)) {
    Set-File "$moved\.clangd" "CompileFlags:`n  CompilationDatabase: out/mywc/debug`n"
    $ErrorActionPreference = 'Continue'
    $text = (& $clangd "--check=$Work\$moved\src\main.cpp" "--query-driver=$(Split-Path $objdump)\g*.exe" 2>&1 | ForEach-Object { "$_" }) -join "`n"
    $ErrorActionPreference = 'Stop'
    $lines = $text -split "`n" | Where-Object { $_ -match '^E\[|successfully executed|Compile command|errors' }
    Add-Result 'clangd finds our headers' ($text.Contains('successfully executed') -and -not $text.Contains('file not found')) ($lines -join ' ')
}

# --- watch ------------------------------------------------------------------------
$program = "#include <stdio.h>`n#include <stdlib.h>`n#include `"value.h`"`nint main(void) { printf(`"value %d\n`", VALUE); fflush(stdout); if (VALUE == 2) system(`"ping -n 100 127.0.0.1 > nul`"); return VALUE; }`n"
Set-File 'watched\main.c' $program
Set-File 'watched\value.h' "#define VALUE 1`n"
# In the watched folder on purpose: what mywc itself writes must not start another build.
$log = "$Work\watched\log.txt"
function Start-Watch([string] $Folder, [string[]] $Arguments) {
    Remove-Item -LiteralPath $log, "$Work\stop.txt" -ErrorAction SilentlyContinue
    $all = ($Arguments | ForEach-Object { ConvertTo-Arg $_ }) -join ' '
    $psi = New-Object System.Diagnostics.ProcessStartInfo "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\ctrl-c.ps1`" -Program `"$bin\mywc.exe`" -Log `"$log`" -Stop `"$Work\stop.txt`""
    $psi.EnvironmentVariables['MYWC_ARGUMENTS'] = "watch $all"
    $psi.EnvironmentVariables['MYWC_TMP'] = $env:TMP
    $psi.EnvironmentVariables['TMP'] = $psi.EnvironmentVariables['TEMP'] = $plainTmp
    $psi.WorkingDirectory = "$Work\$Folder"
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    return [Diagnostics.Process]::Start($psi)
}
function Get-Log {
    if (-not (Test-Path -LiteralPath $log)) { return '' }
    $s = New-Object IO.FileStream $log, 'Open', 'Read', 'ReadWrite'
    try { return (New-Object IO.StreamReader $s).ReadToEnd() } finally { $s.Close() }
}
# Waits until the log has a text that often, but not if mywc ($p) has ended.
function Wait-Log([string] $Name, [string] $Text, [int] $Count = 1) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $ended = $p.HasExited
        $now = Get-Log
        $found = [regex]::Matches($now, [regex]::Escape($Text)).Count
        if ($found -ge $Count) { Add-Result $Name $true "'$Text' after $($clock.ElapsedMilliseconds) ms"; return }
        if ($ended) { break }
        Start-Sleep -Milliseconds 50
    } while ($clock.Elapsed.TotalSeconds -lt 60)
    Add-Result $Name $false "$found times '$Text' instead of $($Count): $now"
}
# The programs that the watched program has started. Use it as @(Get-Pings): PowerShell makes
# nothing out of an empty list.
function Get-Pings { Get-CimInstance Win32_Process -Filter "Name = 'PING.EXE'" | Where-Object { $_.CommandLine -match '-n 100 127' } }
function Wait-NoPing([string] $Name) {
    for ($i = 0; $i -lt 50 -and @(Get-Pings).Count; $i++) { Start-Sleep -Milliseconds 100 }
    Add-Result $Name (@(Get-Pings).Count -eq 0) "$(@(Get-Pings).Count) are left"
}
$p = Start-Watch 'watched' @('main.c')
Wait-Log 'watch: starts the program' 'exit code 1.'
Set-File 'watched\value.h' "#define VALUE 2`n"
Wait-Log 'watch: a changed header' 'value 2'
for ($i = 0; $i -lt 100 -and -not @(Get-Pings).Count; $i++) { Start-Sleep -Milliseconds 100 }
Add-Result 'watch: the program runs, with another one' (@(Get-Pings).Count -eq 1) "$(@(Get-Pings).Count)"
Set-File 'watched\value.h' "#define VALUE nothing`n"
Wait-Log 'watch: an error' "'nothing' undeclared"
Wait-NoPing 'watch: a change ends the program, and what it started'
Set-File 'watched\value.h' "#include `"later.h`"`n"
Wait-Log 'watch: a missing header' 'later.h: No such file'
Set-File 'watched\later.h' "#define VALUE 2`n"
Wait-Log 'watch: the header is there' 'value 2' 2
for ($i = 0; $i -lt 100 -and -not @(Get-Pings).Count; $i++) { Start-Sleep -Milliseconds 100 }
Start-Sleep -Milliseconds 1500
$starts = [regex]::Matches((Get-Log), 'value \d').Count
Add-Result 'watch: starts only after a change' ($starts -eq 3) "$starts starts"
[IO.File]::WriteAllText("$Work\stop.txt", 'Ctrl+C')
$inTime = $p.WaitForExit(20000)
Add-Result 'watch: Ctrl+C' ($inTime -and $p.ExitCode -eq 0) "in time: $inTime; $(Get-Log)"
Wait-NoPing 'watch: Ctrl+C ends the program too'

$p = Start-Watch $moved @('--', 'Eve')
Wait-Log 'watch a project' 'Hi, Eve!'
Edit-File "$moved\src\greeting.cpp" 'Hi' 'Hey'
Wait-Log 'watch a project: a change' 'Hey, Eve!'
Set-File "$moved\src\greeting.hpp" ([IO.File]::ReadAllText("$Work\$moved\src\greeting.hpp") + "// more`n")
Wait-Log 'watch a project: a changed header' 'Hey, Eve!' 2
Start-Sleep -Milliseconds 1500
$starts = [regex]::Matches((Get-Log), ', Eve!').Count
Add-Result 'watch a project: its own files start nothing' ($starts -eq 3) "$starts starts"
[IO.File]::WriteAllText("$Work\stop.txt", 'Ctrl+C')
$inTime = $p.WaitForExit(20000)
Add-Result 'watch a project: Ctrl+C' ($inTime -and $p.ExitCode -eq 0) "in time: $inTime; $(Get-Log)"

Test-Mywc 'tools remove' '.' @('tools', 'remove') 0
Add-Result 'tools remove: they are gone' (-not (Test-Path -LiteralPath $downloads)) $downloads

# --- Result -----------------------------------------------------------------------
$failed = @($results | Where-Object { -not $_.Pass })
$total = "$($results.Count - $failed.Count) of $($results.Count) tests passed"
Write-Host "`n$total"
if ($Summary) {
    $lines = @("### Projects: $total", '', "PC: $pc", '', '| Test | Result | Detail |', '|---|---|---|') + ($results | ForEach-Object {
            "| $($_.Test) | $(if ($_.Pass) { 'pass' } else { '**FAIL**' }) | $($_.Detail -replace '\|', '\|') |" })
    [IO.File]::AppendAllText($Summary, ($lines -join "`n") + "`n")
}
exit [int]($failed.Count -gt 0)
