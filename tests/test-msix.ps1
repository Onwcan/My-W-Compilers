<#
.SYNOPSIS
  Tests the Microsoft Store package: installs it, runs all tests with it, removes it.

.DESCRIPTION
  For a package that make-msix.ps1 made with its test identity. Such a package isn't
  signed, so Windows installs it only for an administrator and only in a test. Made for
  CI and test PCs: it changes the PC that it runs on.
  Works in Windows PowerShell 5.1. Exits with 1 if a test fails.

.PARAMETER Tools
  toolchain\bin of the folder that the package was made from, for looking at the results.

.PARAMETER VSCode
  Tests the package with VS Code too, which gets downloaded (test-vscode.ps1).

.EXAMPLE
  powershell -File .\test-msix.ps1 -Package C:\t\My_W_Compilers-0.3.0-store.msix -Work C:\t\work -Tools C:\t\My_W_Compilers\toolchain\bin
#>
param(
    [Parameter(Mandatory = $true)] [string] $Package,
    [Parameter(Mandatory = $true)] [string] $Work,
    [Parameter(Mandatory = $true)] [string] $Tools,
    [switch] $VSCode,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$name = 'Onwcan.MyWCompilers.Test'
$local = $env:LOCALAPPDATA
$alias = "$local\Microsoft\WindowsApps\mywc.exe"
$env:PATH = "$local\Microsoft\WindowsApps;$env:PATH" # on a normal PC it is there already
New-Item -ItemType Directory -Force $Work | Out-Null
$Work = (Resolve-Path $Work).Path
$Tools = (Resolve-Path $Tools).Path
$script:failed = 0
$rows = New-Object System.Collections.Generic.List[string]

function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    if (-not $Pass) { $script:failed++ }
    $Detail = ($Detail -replace '\s+', ' ').Trim()
    Write-Host ("[{0}] {1}: {2}" -f $(if ($Pass) { 'PASS' } else { 'FAIL' }), $Name, $Detail)
    $rows.Add("| $Name | $(if ($Pass) { 'pass' } else { '**FAIL**' }) | $($Detail -replace '\|', '\|') |")
}

# Everything that the commands write, as one line. A program that doesn't start is a result
# too. The exit code is in $LASTEXITCODE.
function Get-Text([scriptblock] $Commands) {
    $ErrorActionPreference = 'Continue' # an error output of a program is no error here
    $global:LASTEXITCODE = -1
    try { "$(& $Commands 2>&1)" } catch { "$_" }
}

if (Get-AppxPackage $name) { throw "$name is installed already" }
$hadFolder = Test-Path "$local\My_W_Compilers" # from another mywc on this PC
$clock = [Diagnostics.Stopwatch]::StartNew()
Add-AppxPackage -Path $Package -AllowUnsigned
$app = Get-AppxPackage $name
Add-Result 'install' ([bool] $app) "$($clock.ElapsedMilliseconds) ms, $($app.PackageFullName), $($app.InstallLocation)"

try {
    $there = @(Get-ChildItem "$local\Microsoft\WindowsApps" -Filter 'mywc*.exe' -Force | ForEach-Object { $_.Name })
    Add-Result 'both commands are there' ($there -contains 'mywc.exe' -and $there -contains 'mywcpp.exe') ($there -join ', ')

    # The Store's own rules, which it checks only when somebody uploads a package.
    [xml] $manifest = Get-Content "$($app.InstallLocation)\AppxManifest.xml" -Raw
    $programs = @($manifest.Package.Applications.Application)
    $right = @($manifest.Package.Capabilities.ChildNodes | ForEach-Object { $_.Name })
    Add-Result 'the Store takes this package' ($programs.Count -eq 1 -and -not $programs[0].VisualElements.GetAttribute('AppListEntry') -and "$right" -eq 'runFullTrust') "$($programs.Count) program, rights: $right"

    # Programs that users build and run must not notice that mywc comes from a package.
    Copy-Item "$PSScriptRoot\src\package.c" $Work
    $file = "$local\mywc-msix-test.txt"
    Remove-Item $file -ErrorAction SilentlyContinue
    Push-Location $Work
    try {
        $text = Get-Text { & $alias run package.c -- $file }
        Add-Result 'run: a program starts' ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE $text"
        Add-Result 'run: the program is not part of the package' ($text -match 'package: none') $text
        # This script is not part of the package, so it sees only what is really there.
        Add-Result 'run: files below AppData are where they should be' (Test-Path $file) $file
        $elsewhere = @(Get-ChildItem "$local\Packages\$($app.PackageFamilyName)" -Recurse -Filter 'mywc-msix-test.txt' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        Add-Result 'run: and nowhere else' ($elsewhere.Count -eq 0) ($elsewhere -join ', ')

        $cache = "$local\Packages\$($app.PackageFamilyName)\LocalCache\My_W_Compilers\cache"
        $exe = @(Get-ChildItem $cache -Recurse -Filter 'package.exe' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        Add-Result 'run: the cache is in the folder of the package' ($exe.Count -eq 1) "$exe"

        $text = Get-Text { & $alias package.c -o package; & .\package.exe }
        Add-Result 'a finished program is not part of the package' ($text -match 'package: none') $text

        # Both commands start the same program.
        $text = Get-Text { mywcpp new four; mywc new five }
        Add-Result 'mywcpp is for C++, mywc for C' ((Test-Path four\src\main.cpp) -and (Test-Path five\src\main.c)) $text

        # Windows lets nobody outside the package start a program that its manifest doesn't name.
        # mywc starts them, and lets CMake and everything that CMake starts do that too.
        $inside = "$($app.InstallLocation)\toolchain\bin"
        $all = @(Get-ChildItem "$inside\*.exe")
        $refused = @(foreach ($exe in $all) {
                $start = New-Object Diagnostics.ProcessStartInfo $exe.FullName, '--version'
                $start.UseShellExecute = $false
                $start.CreateNoWindow = $true
                try { $p = [Diagnostics.Process]::Start($start); if (-not $p.WaitForExit(5000)) { $p.Kill() } } catch {
                    if ($_.Exception.GetBaseException().NativeErrorCode -eq 5) { $exe.Name } # ERROR_ACCESS_DENIED
                }
            })
        Add-Result 'known limit: others can''t start the tools' ($all.Count -gt 40 -and $refused.Count -eq $all.Count) "$($refused.Count) of $($all.Count) refused"
        $text = Get-Text { & $alias gdb -nh -batch -ex run .\package.exe }
        Add-Result 'a program in gdb is not part of the package' ($text -match 'package: none') "exit $LASTEXITCODE $text"

        $text = Get-Text { & $alias tools install }
        Add-Result 'tools install' ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE $text"
        # CMake starts Ninja, Ninja starts cmd, and cmd starts gcc, ar and windres. Only these three
        # belong to the package.
        $project = @'
cmake_minimum_required(VERSION 3.25)
project(tools LANGUAGES C RC)
add_library(part STATIC part.c)
add_executable(app package.c package.rc)
target_link_libraries(app part)
add_custom_command(OUTPUT made.exe COMMAND gcc -static ${CMAKE_SOURCE_DIR}/package.c -o made.exe && echo linked by cmd)
add_custom_target(by_cmd ALL DEPENDS made.exe)
enable_testing()
add_test(NAME outside COMMAND app)
set_tests_properties(outside PROPERTIES PASS_REGULAR_EXPRESSION "package: none")
'@
        [IO.File]::WriteAllText("$Work\dlls.cpp", "#include <iostream>`nint main() { std::cout << 1; }`n")

        # Everybody must see what the compiler writes below AppData.
        foreach ($folder in "$local\mywc-msix-test", "$env:APPDATA\mywc-msix-test", "$local\Temp\mywc-msix-test") {
            $where = Split-Path $folder
            New-Item -ItemType Directory -Force $folder | Out-Null
            $text = Get-Text { & $alias package.c -o "$folder\one"; & $alias --mywc-dynamic dlls.cpp -o "$folder\two" }
            [IO.File]::WriteAllText("$folder\CMakeLists.txt", $project)
            [IO.File]::WriteAllText("$folder\package.rc", '1 RCDATA { "text" }')
            [IO.File]::WriteAllText("$folder\part.c", "int part(void) { return 1; }`n")
            Copy-Item package.c $folder
            Push-Location $folder
            try {
                $test = Get-Text { & $alias test --verbose }
                Add-Result "a project in $($where): CMake, cmd and gcc" ($LASTEXITCODE -eq 0 -and $test -match 'linked by cmd' -and $test -match '100% tests passed') "exit $LASTEXITCODE $test"
                $text += Get-Text { & $alias init vscode; & $alias new three }
            } finally { Pop-Location }
            $built = 'CMakeCache.txt', 'app.exe', 'libpart.a', 'made.exe' | ForEach-Object { "out\mywc\debug\$_" }
            $hidden = @(@('one.exe', 'two.exe', 'libstdc++-6.dll', '.vscode\tasks.json', 'three\CMakeLists.txt') + $built |
                    Where-Object { -not (Test-Path -LiteralPath "$folder\$_") })
            Add-Result "others see the files in $where" ($hidden.Count -eq 0) "not there: $($hidden -join ', ') ### $text"
            Remove-Item $folder -Recurse -Force
        }
        # Not in a folder of its own, but directly there. Windows hides such files, and mywc says so.
        foreach ($folder in $local, $env:APPDATA) {
            $file2 = "$folder\mywc-msix-direct.exe"
            $text = Get-Text { & $alias package.c -o $file2 }
            $seen = Test-Path $file2
            Add-Result "a file directly in $($folder): mywc tells if others can't see it" ($LASTEXITCODE -eq 0 -and $seen -ne ($text -match "other programs can't see")) "others see it: $seen; $text"
            Remove-Item $file2 -ErrorAction SilentlyContinue
        }

        # Editors start the compiler through a link that leads to the package.
        $link = "$local\Packages\$($app.PackageFamilyName)\LocalCache\My_W_Compilers\app"
        $compiler = "$link\bin\mywc.exe"
        $text = Get-Text { & $compiler -xc++ -E -v -dM nul }
        Add-Result 'editors can start the compiler' ([IO.File]::Exists($compiler) -and $LASTEXITCODE -eq 0 -and $text -match '__cplusplus') "$compiler, exit $LASTEXITCODE"
        $text = Get-Text { & $alias doctor }
        Add-Result 'doctor' ($text -match 'mywc is on PATH' -and $text -match 'GCC \S+ works' -and $text.Contains($compiler)) $text
    } finally {
        Pop-Location
        Remove-Item $file -ErrorAction SilentlyContinue
    }

    # All tests of the zip, in a process of their own because they change its variables.
    $options = @('-Install', $app.InstallLocation, '-PackageFamily', $app.PackageFamilyName, '-Tools', $Tools, '-Work', "$Work\all")
    if ($Summary) { $options += '-Summary', $Summary }
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$PSScriptRoot\run-tests.ps1" $options | Out-Host
    Add-Result 'all tests of the zip' ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
    $options = @('-Install', $app.InstallLocation, '-PackageFamily', $app.PackageFamilyName, '-Tools', $Tools, '-Work', "$Work\projects")
    if ($Summary) { $options += '-Summary', $Summary }
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$PSScriptRoot\test-projects.ps1" $options | Out-Host
    Add-Result 'all tests of projects' ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
    $options = @('-Install', $app.InstallLocation, '-PackageFamily', $app.PackageFamilyName, '-Work', "$Work\programs")
    if ($Summary) { $options += '-Summary', $Summary }
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$PSScriptRoot\test-programs.ps1" $options | Out-Host
    Add-Result 'all tests of programs for Windows and the debugger' ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
    if ($VSCode) {
        $options = @('-Commands', (Split-Path $alias), '-Toolchain', "$($app.InstallLocation)\toolchain", '-Work', "$Work\vscode")
        if ($Summary) { $options += '-Summary', $Summary }
        powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$PSScriptRoot\test-vscode.ps1" $options | Out-Host
        Add-Result 'VS Code' ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
    }
    # Settings > Apps > Reset deletes the app's folder. The link in it leads to the package, which
    # has to stay as it is.
    if (Get-Command Reset-AppxPackage -ErrorAction SilentlyContinue) {
        $before = @(Get-ChildItem $app.InstallLocation -Recurse -File).Count
        $app | Reset-AppxPackage
        $after = @(Get-ChildItem $app.InstallLocation -Recurse -File).Count
        $gone = -not (Test-Path $link)
        Add-Result 'reset: only the link goes' ($gone -and $before -eq $after) "link gone: $gone; $before files, then $after"
        # Windows takes the commands away too. If and when they come back is up to Windows, so the
        # test only says it, and starts mywc from its folder if it has to.
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while (-not (Get-Command $alias -ErrorAction SilentlyContinue) -and $clock.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 100 }
        $start = $alias
        $note = "the command was there after $($clock.ElapsedMilliseconds) ms"
        if (-not (Get-Command $alias -ErrorAction SilentlyContinue)) {
            $start = "$($app.InstallLocation)\bin\mywc.exe"
            $note = "the command didn't come back in 30 s, package: $([bool] (Get-AppxPackage $name))"
        }
        $text = Get-Text { & $start run "$Work\package.c" }
        $back = [IO.File]::Exists($compiler)
        if ($start -ne $alias) {
            # Does it help to register the package again?
            try { Add-AppxPackage -Register "$($app.InstallLocation)\AppxManifest.xml" -DisableDevelopmentMode } catch { $note += "; $_" }
            $note += "; registered again: $([bool] (Get-Command $alias -ErrorAction SilentlyContinue))"
        }
        Add-Result 'reset: the link comes back' ($text -match 'package: none' -and $back) "$note; link: $back; $text"
    }
} catch {
    Add-Result 'the test itself' $false "$_"
} finally {
    if ($app) { $app | Remove-AppxPackage }
}
Add-Result 'remove: the package is gone' (-not (Get-AppxPackage $name) -and -not (Get-ChildItem $alias -Force -ErrorAction SilentlyContinue)) $name
$folders = @("$local\Packages\$($app.PackageFamilyName)")
if (-not $hadFolder) { $folders += "$local\My_W_Compilers" }
# Windows may need a moment to delete the files.
for ($i = 0; $i -lt 20 -and (Test-Path $folders[0]); $i++) { Start-Sleep -Milliseconds 500 }
$left = @($folders | Where-Object { Test-Path $_ })
Add-Result 'remove: nothing is left' ($left.Count -eq 0) "left: $($left -join ', ')"

$total = "$($rows.Count - $script:failed) of $($rows.Count) tests of the Store package passed"
Write-Host "`n$total"
if ($Summary) {
    [IO.File]::AppendAllText($Summary, (@("### $total", '', '| Test | Result | Detail |', '|---|---|---|') + $rows -join "`n") + "`n")
}
exit [int] ($script:failed -gt 0)
