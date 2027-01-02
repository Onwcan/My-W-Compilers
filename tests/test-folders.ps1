<#
.SYNOPSIS
  Tests mywc in unusual folders: odd names, long paths, read-only, a network path, a full disk,
  files that are only in the cloud.

.DESCRIPTION
  Builds single files and projects in such folders, and checks that mywc either works there or
  says what is wrong with the folder. Lets mywc download the official CMake and Ninja (54 MB)
  into the Work folder. Needs cloud-folder.cs next to it, which stands in for OneDrive. For the tests of a deep install folder, the My_W_Compilers folder gets
  another name for a moment. No window opens.
  Works in Windows PowerShell 5.1 and PowerShell 7. Exits with 1 if a test fails.

.PARAMETER Install
  The My_W_Compilers folder from the zip.

.PARAMETER Work
  Gets the files of the tests. A short path, because some tests need room for long ones.

.PARAMETER ChangeWindows
  Also tests what needs changes in Windows, and takes them back at the end: turns long paths
  off and on, shares a folder, gives it a drive letter, and makes a small virtual disk. Needs an
  administrator; made for CI.

.PARAMETER Summary
  A Markdown file for the results. Default: the summary of the GitHub Actions run, if any.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Install,
    [Parameter(Mandatory = $true)] [string] $Work,
    [switch] $ChangeWindows,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$Install = (Resolve-Path $Install).Path
$Work = (New-Item -ItemType Directory -Force (Join-Path $Work (Get-Date -Format 'HHmmss'))).FullName
$appData = (New-Item -ItemType Directory "$Work\app data").FullName
$tmp = (New-Item -ItemType Directory "$Work\tmp").FullName

# Only Windows on PATH: no other compiler, CMake or Ninja.
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
$env:LOCALAPPDATA = $appData
$env:TMP = $env:TEMP = $tmp
foreach ($name in 'CPATH', 'LIBRARY_PATH', 'CFLAGS', 'CXXFLAGS', 'LDFLAGS', 'CMAKE_GENERATOR', 'CMAKE_BUILD_TYPE') {
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
}

$results = New-Object System.Collections.Generic.List[object]
function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    $Detail = ($Detail -replace '\x1b\[[0-9;]*[mK]' -replace '(.)\1{30,}', '$1...$1' -replace '\s+', ' ').Trim()
    $end = if ($Pass) { 400 } else { 3000 }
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

# Runs a program in a folder, with some variables changed. Ends it after $limit seconds.
$limit = 120
function Invoke-Program([string] $Exe, [string] $Folder, [string] $Arguments, [hashtable] $Variables = @{}) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo $Exe, $Arguments
    $psi.WorkingDirectory = $Folder
    foreach ($name in $Variables.Keys) { $psi.EnvironmentVariables[$name] = $Variables[$name] }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $psi.RedirectStandardOutput = $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $psi.StandardErrorEncoding = New-Object Text.UTF8Encoding $false
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try { $p = [Diagnostics.Process]::Start($psi) } catch {
        return [pscustomobject]@{ Exit = -1; Out = ''; Err = ''; Show = "didn't start: $($_.Exception.Message)" }
    }
    $p.StandardInput.Close()
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    $late = ''
    if (-not $p.WaitForExit($limit * 1000)) {
        $late = ', ENDED BY THE TEST'
        & "$env:SystemRoot\System32\taskkill.exe" /f /t /pid $p.Id | Out-Null
    }
    $p.WaitForExit()
    [pscustomobject]@{ Exit = $p.ExitCode; Out = $out.Result; Err = $err.Result
        Show = "exit $($p.ExitCode), $($clock.ElapsedMilliseconds) ms$($late): $($out.Result) $($err.Result)" }
}
function Invoke-Mywc([string] $Folder, [string[]] $Arguments, [hashtable] $Variables = @{}, [string] $Command = 'mywc', [string] $From = $Install) {
    Invoke-Program "$From\bin\$Command.exe" $Folder (($Arguments | ForEach-Object { ConvertTo-Arg $_ }) -join ' ') $Variables
}

# Passes if the exit code fits and the output has all of $Has.
function Test-Result([string] $Name, $r, [int] $Exit, [string[]] $Has = @()) {
    # mywc breaks its longer messages into lines.
    $text = ($r.Out + $r.Err) -replace '\s+', ' '
    $wrong = @($Has | Where-Object { -not $text.Contains($_) } | ForEach-Object { "missing: $_ ### " })
    Add-Result $Name ($r.Exit -eq $Exit -and $wrong.Count -eq 0) "$wrong$($r.Show)"
}

# Windows' own functions take longer paths only with this in front.
function Get-Long([string] $Path) { if ($Path.StartsWith('\\')) { $Path } else { "\\?\$Path" } }

# Writes a file with a time in the past, as if it was saved a while ago.
function Set-Source([string] $Path, [string] $Text) {
    [IO.Directory]::CreateDirectory((Get-Long (Split-Path $Path))) | Out-Null
    [IO.File]::WriteAllText((Get-Long $Path), $Text)
    [IO.File]::SetLastWriteTime((Get-Long $Path), (Get-Date).AddSeconds(-10))
}
$main = "#include <stdio.h>`n#include `"value.h`"`nint main(void) { printf(`"value %d\n`", VALUE); return 0; }`n"
function New-Source([string] $Folder) {
    Set-Source "$Folder\main.c" $main
    Set-Source "$Folder\value.h" "#define VALUE 1`n"
}

# A new folder below $Base whose path has exactly this many characters.
function New-Deep([string] $Base, [int] $Length) {
    $path = $Base
    while ($path.Length -lt $Length) {
        $count = [Math]::Min(50, $Length - $path.Length - 1)
        # No name can have 0 characters, so the one before leaves room for two more.
        if ($Length - $path.Length - 1 - $count -eq 1) { $count-- }
        $path += '\' + 'd' * $count
    }
    [IO.Directory]::CreateDirectory((Get-Long $path)) | Out-Null
    return $path
}

function Get-FreeLetter {
    $used = [IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0, 1) }
    [char[]] 'TUVWXYZ' | Where-Object { $used -notcontains [string] $_ } | Select-Object -Last 1
}

$longPaths = 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'
$longBefore = [int] (Get-ItemProperty $longPaths).LongPathsEnabled
Write-Host "PC: Windows $([Environment]::OSVersion.Version), long paths are $(if ($longBefore) { 'on' } else { 'off' })"
Test-Result 'CMake and Ninja' (Invoke-Mywc $Work @('tools', 'install')) 0 @('are ready')

# --- Odd names ------------------------------------------------------------------
# Every character that Windows allows and that means something to a shell, to gcc, CMake or
# Ninja. The last name has Turkish letters and an emoji, as a user's folder can have; as
# character codes, so that this file stays ASCII.
$letters = 'user ' + -join [char[]] (0x11F, 0x131, 0x15F, 0x130, 0xD83D, 0xDE00)
foreach ($name in 'C# R&D 50% (2)', "it's `$HOME", 'a,b=c+d @e', '[1] {x} ^y!', '%PATH% ~z `', '-dash', $letters) {
    $folder = "$Work\names\$name"
    New-Source $folder
    # Everything in there, as on the PC of a user with this name.
    $own = @{ LOCALAPPDATA = "$folder\app data"; TMP = "$folder\tmp dir"; TEMP = "$folder\tmp dir" }
    foreach ($path in $own.Values) { [IO.Directory]::CreateDirectory($path) | Out-Null }
    Test-Result "$($name): build" (Invoke-Mywc $folder @('main.c', '-o', 'main') $own) 0
    Test-Result "$($name): the program" (Invoke-Program "$folder\main.exe" $folder '') 0 @('value 1')
    $run = @('run', "$folder\main.c")
    Test-Result "$($name): run" (Invoke-Mywc $Work $run $own) 0 @('value 1')
    $exe = @([IO.Directory]::GetFiles("$folder\app data", 'main.exe', 'AllDirectories'))
    $time = if ($exe) { [IO.File]::GetLastWriteTimeUtc($exe[0]).Ticks }
    $r = Invoke-Mywc $Work $run $own
    $same = $exe.Count -eq 1 -and [IO.File]::GetLastWriteTimeUtc($exe[0]).Ticks -eq $time
    Add-Result "$($name): run from the cache" ($r.Exit -eq 0 -and $same) $r.Show
    Set-Source "$folder\value.h" "#define VALUE 2`n"
    Test-Result "$($name): run with a changed header" (Invoke-Mywc $Work $run $own) 0 @('value 2')

    $own.Remove('LOCALAPPDATA') # CMake and Ninja are only in the other one.
    Test-Result "$($name): new project" (Invoke-Mywc $folder @('new', 'app') $own) 0
    # Without a question: mywc knows that the second program is a test.
    Test-Result "$($name): run a project" (Invoke-Mywc "$folder\app" @('run') $own) 0 @('Hello, world!')
    Test-Result "$($name): test a project" (Invoke-Mywc "$folder\app" @('test') $own) 0 @('100% tests passed')
}
$folder = "$Work\names\a;b"
New-Source $folder
Test-Result 'a;b: run' (Invoke-Mywc $folder @('run', 'main.c')) 0 @('value 1')
$r = Invoke-Mywc $folder @('new', 'app')
Test-Result 'a;b: a project says why not' (Invoke-Mywc "$folder\app" @('build')) 1 @('a ; separates', 'another name')

# --- Input and output -----------------------------------------------------------
Set-Source "$Work\lines.c" "#include <stdio.h>`nint main(void) { int unused, n = 0; char b[99]; while (fgets(b, 99, stdin)) n++; printf(`"%d lines\n`", n); return 0; }`n"
Set-Source "$Work\three.txt" "a`nb`nc`n"
$r = Invoke-Program "$env:SystemRoot\System32\cmd.exe" $Work "/d /c `"`"$Install\bin\mywc.exe`" run lines.c <three.txt >out.txt 2>err.txt`""
$out, $err = 'out.txt', 'err.txt' | ForEach-Object { [IO.File]::ReadAllText("$Work\$_") }
Add-Result 'input from a file, output into files' ($r.Exit -eq 0 -and $out.Trim() -eq '3 lines' -and $err.Contains('unused variable')) "exit $($r.Exit), output: $out, messages: $err"

# --- Read-only ------------------------------------------------------------------
$folder = "$Work\read-only files"
New-Source $folder
Get-ChildItem $folder | ForEach-Object { $_.IsReadOnly = $true }
Test-Result 'read-only files: build' (Invoke-Mywc $folder @('main.c', '-o', 'main')) 0
Test-Result 'read-only files: run' (Invoke-Mywc $folder @('run', 'main.c')) 0 @('value 1')

$folder = "$Work\read-only folder"
New-Source $folder
$r = Invoke-Mywc $folder @('new', 'app')
# Nobody can make new files and folders in there, administrators neither.
$me = '*' + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
& "$env:SystemRoot\System32\icacls.exe" $folder /deny "$($me):(OI)(CI)(WD,AD)" | Out-Null
try {
    Test-Result 'read-only folder: run' (Invoke-Mywc $folder @('run', 'main.c')) 0 @('value 1')
    Test-Result 'read-only folder: build' (Invoke-Mywc $folder @('main.c', '-o', 'main')) 1 @('main.exe: Permission denied')
    Test-Result 'read-only folder: new project' (Invoke-Mywc $folder @('new', 'second')) 1 @("can't make the project second")
    Test-Result 'read-only folder: build a project' (Invoke-Mywc "$folder\app" @('build')) 1 @("can't write to")
    $shut = @{ TMP = $folder; TEMP = $folder }
    Test-Result 'read-only folder for temporary files' (Invoke-Mywc $Work @('lines.c', '-o', 'lines') $shut) 1 @("can't write to the folder for temporary files", $folder, 'The variable TMP')
} finally {
    & "$env:SystemRoot\System32\icacls.exe" $folder /remove:d $me | Out-Null
}
$gone = @{ TMP = "$Work\not there"; TEMP = "$Work\not there" }
Set-Source "$Work\new.c" "int main(void) { return 0; }`n" # not in the cache yet
Test-Result 'no folder for temporary files: run' (Invoke-Mywc $Work @('run', 'new.c') $gone) 1 @("the folder for temporary files isn't there", 'not there')
Test-Result 'no folder for temporary files: doctor' (Invoke-Mywc $Work @('doctor') $gone) 1 @("the folder for temporary files isn't there")

# --- Files that are only in the cloud -------------------------------------------
# As in OneDrive with "Files On-Demand", but without an account: see cloud-folder.cs.
$folder = (New-Item -ItemType Directory "$Work\OneDrive - My School").FullName
# Takes the contents of all files in there away from this PC.
function Hide-Files {
    $count = [CloudFolder]::UploadAll($folder, $true)
    $files = @(Get-ChildItem $folder -Recurse -Force -File | Where-Object { $_.Length })
    if ($count -ne $files.Count) { throw "only $count of $($files.Count) files are online only" }
    [CloudFolder]::Fetched() | Out-Null
}
function Invoke-InCloud([string] $Below, [string[]] $Arguments) {
    $r = Invoke-Mywc "$folder$Below" $Arguments
    $fetched = @([CloudFolder]::Fetched() | Select-Object -Unique)
    $r.Err += " fetched: $($fetched.Count) $($fetched -join ', ')"
    $r.Show += " fetched: $($fetched.Count) $($fetched -join ', ')"
    $r
}
function Test-NotFetched([string] $Name, $r, [string] $File) {
    Test-Result $Name $r 1 @("$File is only in the cloud", 'check that OneDrive is running')
}
$problem = ''
try {
    Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\cloud-folder.cs"))
    [CloudFolder]::Start($folder)
} catch { $problem = "$($_.Exception.GetBaseException().Message)" }
if (-not $problem) {
    try {
        New-Source $folder
        Hide-Files
        $r = Invoke-InCloud '' @('main.c', '-o', 'main')
        Test-Result 'online only: build' $r 0 @('fetched: 2 main.c, value.h')
        Hide-Files
        Test-Result 'online only: the program' (Invoke-Program "$folder\main.exe" $folder '') 0 @('value 1')
        Test-Result 'online only: run' (Invoke-InCloud '' @('run', 'main.c')) 0 @('value 1')
        Hide-Files
        $r = Invoke-InCloud '' @('run', 'main.c')
        Test-Result 'online only: run from the cache fetches nothing' $r 0 @('value 1', 'fetched: 0')
        # Fetched again by somebody else: mywc may read it, but it must not build again.
        $exe = @(Get-ChildItem "$appData\My_W_Compilers\cache" -Recurse -Filter main.exe | Sort-Object LastWriteTime)[-1]
        $null = [IO.File]::ReadAllText("$folder\main.c")
        $back = @([CloudFolder]::Fetched()) -join ' '
        $null = Invoke-InCloud '' @('run', 'main.c')
        $now = (Get-Item $exe.FullName).LastWriteTimeUtc
        Add-Result 'online only: back on this PC, still from the cache' ($back -eq 'main.c' -and $now -eq $exe.LastWriteTimeUtc) "fetched $back; built $($exe.LastWriteTimeUtc.Ticks), now $($now.Ticks)"
        Test-Result 'online only: over an old program' (Invoke-InCloud '' @('-g', 'main.c', '-o', 'main')) 0
        $r = Invoke-InCloud '' @('new', 'app')
        Hide-Files
        Test-Result 'online only: run a project' (Invoke-InCloud '\app' @('run')) 0 @('Hello, world!')
        $r = Invoke-InCloud '\app' @('build') # the test program too
        Hide-Files
        Test-Result 'online only: nothing to build' (Invoke-InCloud '\app' @('build')) 0 @('no work to do')
        Hide-Files
        Add-Content "$folder\app\src\greeting.c" '// changed'
        Test-Result 'online only: test a changed project' (Invoke-InCloud '\app' @('test')) 0 @('100% tests passed')

        [CloudFolder]::NoInternet = $true
        Hide-Files
        Test-NotFetched 'no internet: build' (Invoke-InCloud '' @('main.c', '-o', 'main')) 'main.c'
        Test-Result 'no internet: run from the cache' (Invoke-InCloud '' @('run', 'main.c')) 0 @('value 1')
        Test-NotFetched 'no internet: a project' (Invoke-InCloud '\app' @('build')) 'mywc.txt'
        Remove-Item "$folder\app\out" -Recurse -Force
        Test-NotFetched 'no internet: a project without its out folder' (Invoke-InCloud '\app' @('build')) 'CMakePresets.json'
        # Everything that is asked for first is here, and a header isn't.
        Set-Source "$folder\main.c" $main
        Test-NotFetched 'no internet: a header' (Invoke-InCloud '' @('main.c', '-o', 'main')) 'value.h'
        [CloudFolder]::NoInternet = $false
        $r = Invoke-InCloud '\app' @('build')
        Hide-Files
        [CloudFolder]::NoInternet = $true
        foreach ($file in Get-ChildItem "$folder\app" -Recurse -Force -File | Where-Object { $_.Extension -ne '.h' }) {
            [CloudFolder]::Keep($file.FullName)
        }
        Set-Source "$folder\app\src\greeting.c" "#include `"greeting.h`"`n"
        [IO.File]::SetLastWriteTime("$folder\app\src\greeting.c", (Get-Date))
        Test-NotFetched 'no internet: a header of a project' (Invoke-InCloud '\app' @('build')) 'greeting.h'

        # OneDrive isn't running.
        [CloudFolder]::NoInternet = $false
        Hide-Files
        [CloudFolder]::Disconnect()
        Test-NotFetched 'the cloud is away: build' (Invoke-InCloud '' @('main.c', '-o', 'main')) 'main.c'
        Test-NotFetched 'the cloud is away: run a project' (Invoke-InCloud '\app' @('run')) 'mywc.txt'
        [CloudFolder]::Connect()
        Test-Result 'the cloud is back: build' (Invoke-InCloud '' @('main.c', '-o', 'main')) 0
    } finally {
        [CloudFolder]::NoInternet = $false
        [CloudFolder]::Stop()
    }
} elseif ((Get-CimInstance Win32_OperatingSystem).ProductType -ne 1) {
    # Windows Server may not have this part. Everything that users have has it.
    Write-Host "::warning title=Not tested::files that are only in the cloud: $problem"
} else { Add-Result 'online only: the stand-in for OneDrive' $false $problem }

# --- Long paths -----------------------------------------------------------------
Set-Source "$Work\deep.cpp" "#include <windows.h>`n#include <filesystem>`n#include <iostream>`n#include <thread>`nint main() { std::cout << `"deep \n`"; }`n"

# Gives the My_W_Compilers folder a path of this length, for as long as the test runs. A
# virus scanner, for example, can hold a file in there for a moment, so this tries again.
function Rename-Install([string] $From, [string] $To) {
    for ($i = 0; ; $i++) {
        try { [IO.Directory]::Move($From, $To); return } catch { if ($i -gt 100) { throw } }
        Start-Sleep -Milliseconds 100
    }
}
function Use-DeepInstall([int] $Length, [scriptblock] $Test) {
    $parent = Split-Path $Install
    $deep = "$parent\" + 'W' * ($Length - $parent.Length - 1)
    Rename-Install $Install $deep
    try { & $Test $deep } finally { Rename-Install $deep $Install }
}

function Test-ShortEnough {
    $folder = New-Deep "$Work\fits" 235
    New-Source $folder
    Test-Result 'folder with 235 characters: build' (Invoke-Mywc $folder @('main.c', '-o', 'main')) 0
    Test-Result 'folder with 235 characters: run' (Invoke-Mywc $folder @('run', 'main.c')) 0 @('value 1')
    $folder = New-Deep "$Work\fits" 130
    $r = Invoke-Mywc $folder @('new', 'app')
    Test-Result 'project in a folder with 130 characters' (Invoke-Mywc "$folder\app" @('run')) 0 @('Hello, world!')
    Use-DeepInstall 129 {
        param($deep)
        Test-Result 'mywc in a folder with 129 characters' (Invoke-Mywc $Work @('run', 'deep.cpp') @{} 'mywcpp' $deep) 0 @('deep')
    }
}

function Test-TooLong {
    $folder = New-Deep "$Work\long" 300
    New-Source $folder
    Test-Result 'folder with 300 characters' (Invoke-Mywc $Work @('run', "$folder\main.c")) 1 @('this path has 307 characters', 'Windows normally allows 259')
    $file = 'n' * 200 + '.c'
    Set-Source "$Work\$file" "int main(void) { return 0; }`n"
    Test-Result 'file name with 200 characters' (Invoke-Mywc $Work @('run', $file)) 1 @('Windows normally allows 259')
    $folder = New-Deep "$Work\long" 215
    $r = Invoke-Mywc $folder @('new', 'app')
    Test-Result 'project in a folder with 215 characters' (Invoke-Mywc "$folder\app" @('build')) 1 @('the path of this project has 219 characters')
    # Windows uses another folder then.
    $folder = New-Deep "$Work\long" 300
    Test-Result 'temporary files in 300 characters' (Invoke-Mywc $Work @('lines.c', '-o', 'lines') @{ TMP = $folder; TEMP = $folder }) 0
    Use-DeepInstall 170 {
        param($deep)
        Test-Result 'mywc in a folder with 170 characters' (Invoke-Mywc $Work @('deep.cpp', '-o', 'deep') @{} 'mywcpp' $deep) 1 @('has 170 characters', 'Move it to a shorter folder')
        Test-Result 'mywc in a folder with 170 characters: doctor' (Invoke-Mywc $Work @('doctor') @{} 'mywc' $deep) 1 @('has 170 characters')
    }
}

# With long paths on, Windows' own GetTempPath hangs if TMP has more than 260 characters.
function Test-LongTemp {
    $limit = 10 # also for the functions that this one calls
    $folder = New-Deep "$Work\long temp" 261
    $long = @{ TMP = $folder; TEMP = $folder }
    $has = @('temporary files has 261 characters', 'The variable TMP')
    Test-Result 'long paths on, temporary files in 261 characters: build' (Invoke-Mywc $Work @('lines.c', '-o', 'lines') $long) 1 $has
    Test-Result 'long paths on, temporary files in 261 characters: project' (Invoke-Mywc "$Work\names\-dash\app" @('build') $long) 1 $has
    Test-Result 'long paths on, temporary files in 261 characters: doctor' (Invoke-Mywc $Work @('doctor') $long) 1 $has
}

# With long paths on, mywc promises nothing else yet. This only shows what works.
function Show-LongPaths {
    $limit = 10
    function Show([string] $Name, $r) { Write-Host "[INFO] long paths on, $($Name): $(($r.Show -replace '(.)\1{30,}', '$1...$1' -replace '\s+', ' '))" }
    $folder = New-Deep "$Work\long on" 300
    New-Source $folder
    Show 'source in 300' (Invoke-Mywc $Work @('run', "$folder\main.c"))
    Show 'exe in 300' (Invoke-Mywc $Work @('lines.c', '-o', "$folder\lines"))
    $most = New-Deep "$Work\long temp" 260
    Show 'temporary files in 260' (Invoke-Mywc $Work @('lines.c', '-o', 'lines2') @{ TMP = $most; TEMP = $most })
    Show 'cache in 300' (Invoke-Mywc $Work @('run', 'lines.c') @{ LOCALAPPDATA = $folder })
    $folder = New-Deep "$Work\long on" 215
    $r = Invoke-Mywc $folder @('new', 'app')
    Show 'project in 215' (Invoke-Mywc "$folder\app" @('run'))
    Use-DeepInstall 170 { param($deep) Show 'mywc in 170' (Invoke-Mywc $Work @('deep.cpp', '-o', 'deep') @{} 'mywcpp' $deep) }
}

if ($ChangeWindows) {
    try {
        Set-ItemProperty $longPaths LongPathsEnabled 0
        Test-ShortEnough
        Test-TooLong
        Set-ItemProperty $longPaths LongPathsEnabled 1
        Test-LongTemp
        Show-LongPaths
    } finally {
        Set-ItemProperty $longPaths LongPathsEnabled $longBefore
    }
} else {
    Test-ShortEnough
    if ($longBefore) { Test-LongTemp } else { Test-TooLong }
}

# --- A network path -------------------------------------------------------------
# Windows shares every drive with administrators, also with those of this PC.
$share = "\\localhost\$($Work.Substring(0, 1))`$"
$below = $Work.Substring(2)
if ($ChangeWindows) {
    # A share of its own, so that this never depends on the settings of the PC.
    & "$env:SystemRoot\System32\net.exe" share "mywc-test=$Work" "/grant:$env:USERNAME,FULL" | Out-Null
    $share = '\\localhost\mywc-test'
    $below = ''
}
$folder = "$share$below\network"
if ($ChangeWindows -or (Test-Path "$share$below")) {
    New-Source $folder
    Test-Result 'network path: build' (Invoke-Mywc $folder @('main.c', '-o', 'main')) 0
    Test-Result 'network path: run' (Invoke-Mywc $folder @('run', 'main.c')) 0 @('value 1')
    Test-Result 'network path: new project' (Invoke-Mywc $folder @('new', 'app')) 0
    Test-Result 'network path: a project says why not' (Invoke-Mywc "$folder\app" @('build')) 1 @('network folder', "net use Z: $share", "build in Z:$below\network\app")
    if ($ChangeWindows) {
        # What that message says, with a letter that is free.
        $letter = "$(Get-FreeLetter):"
        & "$env:SystemRoot\System32\net.exe" use $letter $share /persistent:no | Out-Null
        try {
            $there = "$letter$below\network\app"
            Test-Result 'network path with a drive letter: run a project' (Invoke-Mywc $there @('run')) 0 @('Hello, world!')
            Test-Result 'network path with a drive letter: test a project' (Invoke-Mywc $there @('test')) 0 @('100% tests passed')
        } finally {
            & "$env:SystemRoot\System32\net.exe" use $letter /delete /y | Out-Null
        }
    }
} else {
    Write-Host "[SKIP] a network path: $share isn't open for this user"
}
if ($ChangeWindows) { & "$env:SystemRoot\System32\net.exe" share mywc-test /delete /y | Out-Null }

# --- A full disk ----------------------------------------------------------------
function Invoke-Diskpart([string[]] $Lines) {
    [IO.File]::WriteAllLines("$Work\diskpart.txt", $Lines)
    $text = & "$env:SystemRoot\System32\diskpart.exe" /s "$Work\diskpart.txt"
    if ($LASTEXITCODE -ne 0) { throw "diskpart failed: $text" }
}
# Fills the disk up to this many free bytes. 0 or more; -1 empties it again.
function Set-Free([long] $Bytes) {
    [IO.File]::Delete("$disk\fill")
    if ($Bytes -lt 0) { return }
    $file = [IO.File]::Create("$disk\fill")
    try { $file.SetLength([Math]::Max([long] 0, (New-Object IO.DriveInfo $disk).AvailableFreeSpace - $Bytes)) } finally { $file.Dispose() }
}
if ($ChangeWindows) {
    $disk = "$(Get-FreeLetter):"
    Invoke-Diskpart @("create vdisk file=`"$Work\small.vhdx`" maximum=160 type=expandable", 'attach vdisk',
        'online disk noerr', 'attributes disk clear readonly noerr', 'convert gpt', 'create partition primary', 'format fs=ntfs quick', "assign letter=$($disk[0])")
    try {
        $there = @{ LOCALAPPDATA = "$disk\app data" }
        New-Source "$disk\work"
        Set-Free 0
        $r = Invoke-Mywc "$disk\work" @('main.c', '-o', 'main')
        Add-Result 'full disk: build' ($r.Exit -eq 1 -and "$($r.Out)$($r.Err)".Trim()) $r.Show
        # Windows may still find room for files as small as these.
        $r = Invoke-Mywc "$disk\work" @('new', 'app')
        $files = @(Get-ChildItem "$disk\work\app" -Recurse -File -Force -ErrorAction SilentlyContinue)
        $whole = $files.Count -gt 5 -and @($files | Where-Object { $_.Length -eq 0 }).Count -eq 0
        Add-Result 'full disk: a new project is complete, or not there' (($r.Exit -eq 0 -and $whole) -or ($r.Exit -eq 1 -and $files.Count -eq 0)) "$($files.Count) files. $($r.Show)"
        $r = Invoke-Mywc $Work @('run', 'lines.c') $there
        Add-Result 'full disk: run' ($r.Exit -eq 1 -and "$($r.Out)$($r.Err)".Trim()) $r.Show
        Set-Free 5MB
        Test-Result 'full disk: tools install' (Invoke-Mywc $Work @('tools', 'install') $there) 1 @('nothing was changed', 'Is the disk full?')
        $left = @(Get-ChildItem "$disk\app data\My_W_Compilers\tools" -Force -ErrorAction SilentlyContinue)
        Add-Result 'full disk: nothing is left of the download' ($left.Count -eq 0) "$left"
        Set-Free -1
        Test-Result 'the disk has room again: run' (Invoke-Mywc $Work @('run', 'lines.c') $there) 0 @('0 lines')

        # The disk gets full at different moments: while the program is linked, or while mywc
        # writes down which files it was made from. Then the last of these files changes, and
        # mywc must never start the old program.
        $names = 100..199 | ForEach-Object { "a_header_with_a_long_name_$_.h" }
        foreach ($name in $names) { Set-Source "$Work\record\$name" "#define V$($name.Substring(26, 3)) 1`n" }
        $sum = (100..199 | ForEach-Object { "V$_" }) -join ' + '
        Set-Source "$Work\record\many.c" ("#include <stdio.h>`n" + (($names | ForEach-Object { "#include `"$_`"`n" }) -join '') + "int main(void) { printf(`"sum %d\n`", $sum); return 0; }`n")
        $r = Invoke-Mywc "$Work\record" @('run', 'many.c') $there
        $cache = "$disk\app data\My_W_Compilers\cache"
        $size = (Get-ChildItem $cache -Recurse -Filter many.exe | Select-Object -First 1).Length
        $wrong = @(); $built = 0; $recorded = 0
        for ($free = $size - 8KB; $free -le $size + 60KB; $free += 4KB) {
            Set-Free -1
            $r = Invoke-Mywc $Work @('cache', 'clean') $there
            Set-Source "$Work\record\$($names[-1])" "#define V199 1`n"
            Set-Free $free
            $first = Invoke-Mywc "$Work\record" @('run', 'many.c') $there
            Set-Free -1
            if ($first.Out.Contains('sum 100')) { $built++ }
            if (Get-ChildItem $cache -Recurse -Filter build.txt -ErrorAction SilentlyContinue) { $recorded++ }
            Set-Source "$Work\record\$($names[-1])" "#define V199 2`n"
            $second = Invoke-Mywc "$Work\record" @('run', 'many.c') $there
            if (-not $second.Out.Contains('sum 101')) { $wrong += "$free bytes: $($second.Show)" }
        }
        Add-Result 'full disk: never an old program' ($wrong.Count -eq 0) "18 sizes: $built programs built, $recorded of them recorded. $wrong"
    } finally {
        Invoke-Diskpart @("select vdisk file=`"$Work\small.vhdx`"", 'detach vdisk')
        Remove-Item "$Work\small.vhdx"
    }
}

# --- Result ---------------------------------------------------------------------
$failed = @($results | Where-Object { -not $_.Pass })
$total = "$($results.Count - $failed.Count) of $($results.Count) tests passed"
Write-Host "`n$total"
if ($Summary) {
    $lines = @("### Unusual folders: $total", '', '| Test | Result | Detail |', '|---|---|---|') + ($results | ForEach-Object {
            "| $($_.Test -replace '\|', '\|') | $(if ($_.Pass) { 'pass' } else { '**FAIL**' }) | $($_.Detail -replace '\|', '\|') |" })
    [IO.File]::AppendAllText($Summary, ($lines -join "`n") + "`n")
}
exit [int]($failed.Count -gt 0)
