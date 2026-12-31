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

.PARAMETER Virtual
  Without the special right unvirtualizedResources, which Microsoft has to approve. Then only the
  package itself sees the files that its programs create below AppData.

.PARAMETER Try
  The Store takes every version number only once. This number, 0 to 9, makes another one for the
  same version of mywc.

.PARAMETER Name
  Name, Publisher and PublisherName: for the Store, exactly as Partner Center shows them.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Folder,
    [Parameter(Mandatory = $true)] [string] $Out,
    [string] $Name = 'Onwcan.MyWCompilers.Test',
    # Windows installs an unsigned package only with this number in its publisher.
    [string] $Publisher = 'CN=Onwcan, OID.2.25.311729368913984317654407730594956997722=1',
    [string] $PublisherName = 'Onwcan (Onur Can Urhan)',
    [switch] $Virtual,
    [ValidateRange(0, 9)] [int] $Try = 0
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
# 0.3.1 becomes 1.0.3010.0, and 1.0.0 becomes 1.0.10000.0, because every version must be
# higher than the ones before it. The last digit is the number of the try. From 1.1.0 on, the
# third number is ten times the one of mywc: 1.1.2 becomes 1.1.20.0.
$version = [version] [regex]::Match((Get-Content "$repo\crates\mywc\Cargo.toml" -Raw), '(?m)^version = "([^"]+)"').Groups[1].Value
$last = 10 * $version.Build + $Try
$packageVersion = if ($version -ge [version] '1.1.0') { "$($version.Major).$($version.Minor).$last.0" }
elseif ($version.Major) { "1.0.$(10000 + $last).0" }
else { "1.0.$(1000 * $version.Minor + $last).0" }

$manifest = Get-Content "$PSScriptRoot\AppxManifest.xml" -Raw
$values = @{ NAME = $Name; PUBLISHER = $Publisher; PUBLISHER_NAME = $PublisherName; VERSION = $packageVersion }
foreach ($key in $values.Keys) { $manifest = $manifest.Replace("@$key@", [Security.SecurityElement]::Escape($values[$key])) }
if ($Virtual) {
    # The element, the comment above it, and the right.
    $manifest = [regex]::Replace($manifest, '(?s)\s*<!-- Otherwise only this package.*?</desktop6:FileSystemWriteVirtualization>', '')
    $manifest = [regex]::Replace($manifest, '\s*<rescap:Capability Name="unvirtualizedResources" />', '')
    if ($manifest -match 'irtualiz') { throw 'AppxManifest.xml has changed: the special right is still in it' }
}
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

$package = "$Out\My_W_Compilers-$version-store$(if ($Virtual) { '-virtual' }).msix"
$log = & $makeappx.FullName pack /o /f "$Out\files.txt" /p $package
if ($LASTEXITCODE -ne 0) { throw "makeappx ended with exit code ${LASTEXITCODE}:`n$($log | Select-Object -Last 15 | Out-String)" }
Remove-Item "$Out\files.txt", "$Out\AppxManifest.xml"
'{0}: {1:N0} MB, version {2}' -f $package, ((Get-Item $package).Length / 1MB), $packageVersion
