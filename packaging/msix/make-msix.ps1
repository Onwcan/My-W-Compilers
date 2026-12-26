<#
.SYNOPSIS
  Makes the Microsoft Store package (MSIX) from a finished My_W_Compilers folder.

.DESCRIPTION
  The package isn't signed: Microsoft signs it when it comes from the Store. Without other
  values, it gets an identity that Windows accepts only for tests (tests\test-msix.ps1).
  Needs the Windows SDK. Works in Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Folder
  The finished folder, the one that holds bin\mywc.exe. It isn't changed.

.PARAMETER Out
  Gets the package.

.PARAMETER Name
  Name, Publisher and PublisherName: for the Store, exactly as Partner Center shows them.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Folder,
    [Parameter(Mandatory = $true)] [string] $Out,
    [string] $Name = 'Onwcan.MyWCompilers.Test',
    # Windows installs an unsigned package only with this number in its publisher.
    [string] $Publisher = 'CN=Onwcan, OID.2.25.311729368913984317654407730594956997722=1',
    [string] $PublisherName = 'Onwcan (Onur Can Urhan)'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$repo = Split-Path (Split-Path $PSScriptRoot)
$Folder = (Resolve-Path $Folder).Path.TrimEnd('\')
$Out = (New-Item -ItemType Directory -Force $Out).FullName

$sdk = "${env:ProgramFiles(x86)}\Windows Kits\10\bin"
$makeappx = Get-ChildItem "$sdk\10.*\x64\makeappx.exe" -ErrorAction SilentlyContinue |
    Sort-Object { [version] $_.Directory.Parent.Name } | Select-Object -Last 1
if (-not $makeappx) { throw "makeappx.exe isn't in $sdk. It is part of the Windows SDK." }

# The Store allows no version that starts with 0 and keeps the last number for itself. So
# 0.2.1 becomes 1.0.201.0, and 1.0.0 becomes 1.0.10000.0, because every version must be
# higher than the ones before it. From 1.1.0 on, the numbers stay as they are.
$version = [version] [regex]::Match((Get-Content "$repo\crates\mywc\Cargo.toml" -Raw), '(?m)^version = "([^"]+)"').Groups[1].Value
$packageVersion = if ($version -ge [version] '1.1.0') { "$version.0" }
elseif ($version.Major) { "1.0.$(10000 + $version.Build).0" }
else { "1.0.$(100 * $version.Minor + $version.Build).0" }

$manifest = Get-Content "$PSScriptRoot\AppxManifest.xml" -Raw
$values = @{ NAME = $Name; PUBLISHER = $Publisher; PUBLISHER_NAME = $PublisherName; VERSION = $packageVersion }
foreach ($key in $values.Keys) { $manifest = $manifest.Replace("@$key@", [Security.SecurityElement]::Escape($values[$key])) }
$number = 0
$tools = foreach ($exe in Get-ChildItem "$Folder\toolchain\bin\*.exe") {
    $number++
    @"
    <Application Id="tool$number" Executable="toolchain\bin\$($exe.Name)" EntryPoint="Windows.FullTrustApplication">
      <uap:VisualElements DisplayName="My_W_Compilers: $($exe.BaseName)" Description="$($exe.BaseName) of My_W_Compilers" AppListEntry="none"
        BackgroundColor="transparent" Square150x150Logo="msix\icon-150.png" Square44x44Logo="msix\icon-44.png" />
    </Application>

"@
}
$manifest = $manifest.Replace('  </Applications>', "$(-join $tools)  </Applications>")
[IO.File]::WriteAllText("$Out\AppxManifest.xml", $manifest)

# What goes into the package, and where: "file on this PC" "file in the package"
$lines = @('[Files]', "`"$Out\AppxManifest.xml`" `"AppxManifest.xml`"")
$lines += Get-ChildItem "$PSScriptRoot\*.png" | ForEach-Object { "`"$($_.FullName)`" `"msix\$($_.Name)`"" }
# install.ps1 is for the zip: Windows itself makes the commands of a package work.
$lines += Get-ChildItem $Folder -Recurse -File -Force | Where-Object { $_.FullName -ne "$Folder\install.ps1" } | ForEach-Object { "`"$($_.FullName)`" `"$($_.FullName.Substring($Folder.Length + 1))`"" }
[IO.File]::WriteAllLines("$Out\files.txt", [string[]] $lines)

$package = "$Out\My_W_Compilers-$version-store.msix"
$log = & $makeappx.FullName pack /o /f "$Out\files.txt" /p $package
if ($LASTEXITCODE -ne 0) { throw "makeappx ended with exit code ${LASTEXITCODE}:`n$($log | Select-Object -Last 15 | Out-String)" }
Remove-Item "$Out\files.txt", "$Out\AppxManifest.xml"
'{0}: {1:N0} MB, version {2}' -f $package, ((Get-Item $package).Length / 1MB), $packageVersion
