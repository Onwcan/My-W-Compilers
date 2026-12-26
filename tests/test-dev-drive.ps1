<#
.SYNOPSIS
  Tests that "mywc doctor" recognizes a Dev Drive.

.DESCRIPTION
  Makes a virtual disk, formats it as a Dev Drive, and removes it again. Needs an
  administrator; made for CI.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Install,
    [Parameter(Mandatory = $true)] [string] $Work
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$mywc = (Resolve-Path "$Install\bin\mywc.exe").Path
New-Item -ItemType Directory -Force $Work | Out-Null
$disk = Join-Path (Resolve-Path $Work).Path 'dev-drive.vhdx'
$script = Join-Path $Work 'diskpart.txt'

function Invoke-Diskpart([string[]] $Lines) {
    [IO.File]::WriteAllLines($script, $Lines)
    $text = & "$env:SystemRoot\System32\diskpart.exe" /s $script
    if ($LASTEXITCODE -ne 0) { throw "diskpart failed: $text" }
}

function Get-Doctor([string] $Folder) {
    Push-Location $Folder
    try { "$(& $mywc doctor)" } finally { Pop-Location }
}

$before = Get-Doctor $Work
# The file grows only as far as it is used; 50 GB is the smallest Dev Drive.
Invoke-Diskpart @("create vdisk file=`"$disk`" maximum=52000 type=expandable", 'attach vdisk',
    'online disk noerr', 'attributes disk clear readonly noerr', 'convert gpt', 'create partition primary', 'assign letter=V')
try {
    Format-Volume -DriveLetter V -DevDrive -Force -Confirm:$false | Out-Null
    New-Item -ItemType Directory 'V:\my project' | Out-Null
    $there = Get-Doctor 'V:\my project'
    $windows = "$(& "$env:SystemRoot\System32\fsutil.exe" devdrv query V:)"
} finally {
    Invoke-Diskpart @("select vdisk file=`"$disk`"", 'detach vdisk')
    Remove-Item $disk
}

# Windows trusts a Dev Drive that it made itself. fsutil says what it thinks of this one.
$expected = if ($windows -match 'untrusted') { "a Dev Drive that Windows doesn't trust" } else { '[ok] This folder is on a Dev Drive' }
$ok = $there.Contains($expected) -and -not $before.Contains('This folder is on a Dev Drive')
Write-Host "[$(if ($ok) { 'PASS' } else { 'FAIL' })] doctor recognizes a Dev Drive"
if (-not $ok) { Write-Host "on the Dev Drive: $there`nelsewhere: $before" }
Write-Host "Windows says: $windows"
exit [int] (-not $ok)
