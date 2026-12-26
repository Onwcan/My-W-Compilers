<#
.SYNOPSIS
  Puts mywc and the toolchain together: the My_W_Compilers folder and its zip.

.DESCRIPTION
  Runs on Windows, because it compiles the files in resources\ with the toolchain
  itself, and Rust, because mywc.exe contains parts of Rust's standard library, whose
  notices go into the zip. Works in Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Toolchain
  The mingw64 folder of a finished toolchain. It is moved, not copied.

.PARAMETER Mywc
  The release build of mywc.exe.

.PARAMETER Out
  Gets the My_W_Compilers folder and the zip.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Toolchain,
    [Parameter(Mandatory = $true)] [string] $Mywc,
    [Parameter(Mandatory = $true)] [string] $Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$repo = Split-Path $PSScriptRoot
$Toolchain = (Resolve-Path $Toolchain).Path
$Mywc = (Resolve-Path $Mywc).Path
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path
$root = Join-Path $Out 'My_W_Compilers'
if (Test-Path $root) { throw "$root is there already" }

$link = Join-Path $root 'share\link'
New-Item -ItemType Directory -Force "$root\bin", "$link\utf8" | Out-Null
Move-Item $Toolchain "$root\toolchain"
Copy-Item $Mywc "$root\bin\mywc.exe"
Copy-Item $Mywc "$root\bin\mywcpp.exe"
Copy-Item "$repo\LICENSE", "$repo\packaging\README.txt" $root
Copy-Item "$repo\resources\LICENSE", "$repo\resources\*.specs" $link

function Invoke-Checked([string] $Program, [string[]] $Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program ended with exit code $LASTEXITCODE" }
}

# windres starts gcc itself, so gcc has to be on PATH. Relative paths keep this PC's
# folders out of the results.
$oldPath = $env:PATH
$env:PATH = "$root\toolchain\bin;$env:SystemRoot\System32;$env:SystemRoot"
Push-Location "$repo\resources"
try {
    Invoke-Checked 'gcc.exe' @('-c', '-O2', '-Wall', '-Wextra', '-Werror', 'mywc-utf8.c', '-o', "$link\utf8\mywc-utf8.o")
    Invoke-Checked 'windres.exe' @('mywc-utf8.rc', '-o', "$link\utf8\default-manifest.o")
} finally {
    Pop-Location
    $env:PATH = $oldPath
}

# Every program that users build contains parts of mingw-w64, whose licenses ask for their
# notices to come along. As one file, it is easy to share.
$mingw = "$root\toolchain\share\licenses\mingw-w64"
$texts = @(foreach ($name in 'COPYING.MinGW-w64-runtime_COPYING.MinGW-w64-runtime.txt', 'winpthreads_COPYING') {
        [IO.File]::ReadAllText("$mingw\$name").Replace("`r`n", "`n").Trim()
    })
$intro = "Programs built with My_W_Compilers contain parts of mingw-w64: its C runtime, and often`n" +
    "its thread library, winpthreads. If you share such a program, put this file next to it."
$line = "`n`n" + '-' * 78 + "`n`n"
[IO.File]::WriteAllText("$root\NOTICES-for-your-programs.txt", ((@($intro) + $texts) -join $line).Replace("`n", "`r`n") + "`r`n")

# The same for mywc.exe itself, with the list that comes with the Rust that built it.
$rust = & rustc --print sysroot
if ($LASTEXITCODE -ne 0) { throw 'rustc is needed for the notices of its standard library' }
New-Item -ItemType Directory -Force "$root\share\licenses" | Out-Null
Copy-Item "$rust\share\doc\rust\COPYRIGHT-library.html" "$root\share\licenses\rust-standard-library.html"

$version = [regex]::Match((Get-Content "$repo\crates\mywc\Cargo.toml" -Raw), '(?m)^version = "([^"]+)"').Groups[1].Value
$zip = Join-Path $Out "My_W_Compilers-$version-x64.zip"
Invoke-Checked "$env:SystemRoot\System32\tar.exe" @('-a', '-c', '-f', $zip, '-C', $Out, 'My_W_Compilers')
'{0}: {1:N0} MB, SHA-256 {2}' -f $zip, ((Get-Item $zip).Length / 1MB), (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
