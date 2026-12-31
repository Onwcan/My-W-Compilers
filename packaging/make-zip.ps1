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
$version = [regex]::Match((Get-Content "$repo\crates\mywc\Cargo.toml" -Raw), '(?m)^version = "([^"]+)"').Groups[1].Value

$link = Join-Path $root 'share\link'
New-Item -ItemType Directory -Force "$root\bin", "$link\utf8" | Out-Null
Move-Item $Toolchain "$root\toolchain"
Copy-Item $Mywc "$root\bin\mywc.exe"
Copy-Item $Mywc "$root\bin\mywcpp.exe"
Copy-Item "$repo\LICENSE", "$repo\packaging\README.txt", "$repo\packaging\install.ps1" $root
# Most guides call it make.
Copy-Item "$root\toolchain\bin\mingw32-make.exe" "$root\toolchain\bin\make.exe"
# make's own name for the C compiler, which most makefiles use: $(CC).
Copy-Item "$root\toolchain\bin\gcc.exe" "$root\toolchain\bin\cc.exe"
Copy-Item "$repo\resources\LICENSE", "$repo\resources\*.specs", "$repo\resources\mywc.cmake" $link

function Invoke-Checked([string] $Program, [string[]] $Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program ended with exit code $LASTEXITCODE" }
}

# Puts the version info into a finished program. Not with a build script of Rust: that would
# be a new, unsigned program on every PC that builds mywc, and Smart App Control blocks those.
Add-Type -Namespace MyWC -Name Resource -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern IntPtr BeginUpdateResourceW(string file, bool deleteOld);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool UpdateResourceW(IntPtr update, IntPtr type, IntPtr name, ushort language, byte[] data, uint size);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool EndUpdateResourceW(IntPtr update, bool discard);
'@
function Add-VersionInfo([string] $Name, [string] $Description) {
    $text = Get-Content "$repo\packaging\version.rc" -Raw
    $values = @{ NAME = $Name; DESCRIPTION = $Description; VERSION = $version; NUMBERS = "$($version -replace '\.', ','),0" }
    foreach ($key in $values.Keys) { $text = $text.Replace("@$key@", $values[$key]) }
    [IO.File]::WriteAllText("$Out\version.rc", $text)
    Invoke-Checked 'windres.exe' @("$Out\version.rc", '-O', 'res', '-o', "$Out\version.res")
    # The file starts with an empty resource of 32 bytes. Ours begins with the sizes of its
    # data and of its header.
    $res = [IO.File]::ReadAllBytes("$Out\version.res")
    $data = New-Object byte[] ([BitConverter]::ToInt32($res, 32))
    [Array]::Copy($res, 32 + [BitConverter]::ToInt32($res, 36), $data, 0, $data.Length)
    Remove-Item "$Out\version.rc", "$Out\version.res"
    # A virus scanner can hold a new file for a moment, so this tries again for a while.
    for ($i = 1; ; $i++) {
        $update = [MyWC.Resource]::BeginUpdateResourceW("$root\bin\$Name.exe", $false)
        if ($update -ne [IntPtr]::Zero -and
            [MyWC.Resource]::UpdateResourceW($update, [IntPtr] 16, [IntPtr] 1, 0x409, $data, $data.Length) -and
            [MyWC.Resource]::EndUpdateResourceW($update, $false)) { return }
        $code = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        $null = [MyWC.Resource]::EndUpdateResourceW($update, $true)
        if ($i -eq 50) { throw "can't write the version info of $Name.exe: Windows error $code" }
        Start-Sleep -Milliseconds 100
    }
}

# windres starts gcc itself, so gcc has to be on PATH. Relative paths keep this PC's
# folders out of the results.
$oldPath = $env:PATH
$env:PATH = "$root\toolchain\bin;$env:SystemRoot\System32;$env:SystemRoot"
Push-Location "$repo\resources"
try {
    Invoke-Checked 'gcc.exe' @('-c', '-O2', '-Wall', '-Wextra', '-Werror', 'mywc-utf8.c', '-o', "$link\utf8\mywc-utf8.o")
    Invoke-Checked 'windres.exe' @('mywc-utf8.rc', '-o', "$link\utf8\default-manifest.o")
    Add-VersionInfo 'mywc' 'build and run C programs'
    Add-VersionInfo 'mywcpp' 'build and run C++ programs'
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

$zip = Join-Path $Out "My_W_Compilers-$version-x64.zip"
Invoke-Checked "$env:SystemRoot\System32\tar.exe" @('-a', '-c', '-f', $zip, '-C', $Out, 'My_W_Compilers')
'{0}: {1:N0} MB, SHA-256 {2}' -f $zip, ((Get-Item $zip).Length / 1MB), (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
