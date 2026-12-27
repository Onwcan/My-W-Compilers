<#
.SYNOPSIS
  Lists every program and DLL that we ship: what it is, what it is built from, whether it is
  signed, and its checksum.

.DESCRIPTION
  Looks into every file of the My_W_Compilers folder, whatever its name, and explains what it
  finds with packaging\shipped-files.txt. Only reads files and starts none of them. Works in
  Windows PowerShell 5.1 and PowerShell 7. Exits with 1 if a file isn't explained, or if a line
  of shipped-files.txt has no file.

.PARAMETER Folder
  The My_W_Compilers folder, unpacked from the zip.

.PARAMETER Setup
  The finished installer.

.PARAMETER Uninstaller
  The uninstaller that it writes: unins000.exe in the folder it installed to.

.PARAMETER Archive
  Finished archives. Only their checksums go into the list.

.PARAMETER Out
  Gets files.csv, for other programs, and files.md, for people.

.PARAMETER Summary
  A Markdown file that gets the short version. Default: the summary of the GitHub Actions run,
  if any.

.EXAMPLE
  .\packaging\list-files.ps1 -Folder C:\t\My_W_Compilers -Out C:\t\list
#>
param(
    [Parameter(Mandatory = $true)] [string] $Folder,
    [Parameter(Mandatory = $true)] [string] $Out,
    [string] $Setup,
    [string] $Uninstaller,
    [string[]] $Archive = @(),
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$repo = Split-Path $PSScriptRoot
$Folder = (Resolve-Path $Folder).Path.TrimEnd('\')
$Out = (New-Item -ItemType Directory -Force $Out).FullName
$problems = New-Object System.Collections.Generic.List[string]

function Get-Hash([string] $File) { (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant() }
function Get-Match([string] $File, [string] $Pattern) {
    $found = [regex]::Match([IO.File]::ReadAllText($File), $Pattern)
    if (-not $found.Success) { throw "$File doesn't contain $Pattern" }
    $found.Groups[1].Value
}

# --- What it is built from ----------------------------------------------------
$parts = @{}
foreach ($line in [IO.File]::ReadAllLines("$repo\toolchain\sources.txt")) {
    if ($line -match '^([^#\s]\S*)\s+(\S+)\s+(\S+)\s+([0-9a-f]{64})\s') {
        $patches = @(Get-ChildItem "$repo\toolchain\patches\$($Matches[1])\*.patch" -ErrorAction SilentlyContinue)
        $parts[$Matches[1]] = @{ Version = $Matches[2]; Source = $Matches[3]; Hash = $Matches[4]; Patches = $patches.Count; KeptIn = 'toolchain' }
    }
}
$commit = "$(git -C $repo rev-parse HEAD)"
$parts['mywc'] = @{ Version = Get-Match "$repo\crates\mywc\Cargo.toml" '(?m)^version = "([^"]+)"'
    Source = "crates/mywc, commit $commit"; Hash = ''; Patches = 0; KeptIn = 'crates/mywc' }
$inno = Get-Match "$repo\packaging\setup\make-setup.ps1" "innoVersion = '([^']+)'"
$parts['inno-setup'] = @{ Version = $inno; Source = "innosetup-$inno-x64.exe"
    Hash = Get-Match "$repo\packaging\setup\make-setup.ps1" "innoHash = '([^']+)'"; Patches = 0; KeptIn = 'packaging/setup' }

$known = @(foreach ($line in [IO.File]::ReadAllLines("$PSScriptRoot\shipped-files.txt")) {
        if ($line -match '^\s*(#|$)') { continue }
        $columns = @($line.Trim() -split '\s{2,}')
        if ($columns.Count -ne 4) { throw "shipped-files.txt: 4 columns are needed: $line" }
        $also = @($columns[2].Split(',') | Where-Object { $_ -ne '-' })
        foreach ($name in @($columns[1]) + $also) { if (-not $parts.ContainsKey($name)) { throw "shipped-files.txt: there is no part $name`: $line" } }
        [pscustomobject]@{ Pattern = $columns[0]; Part = $columns[1]; Also = $also; What = $columns[3]; Files = 0 }
    })

# --- The files ----------------------------------------------------------------
# The processor that a program or DLL is made for, or nothing if the file is something else.
function Get-Processor([string] $File) {
    $stream = [IO.File]::OpenRead($File)
    try {
        $reader = New-Object IO.BinaryReader $stream
        if ($stream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5A4D) { return }
        $stream.Position = 60
        $start = $reader.ReadUInt32()
        if ($start + 6 -gt $stream.Length) { return }
        $stream.Position = $start
        if ($reader.ReadUInt32() -ne 0x4550) { return }
        $machine = $reader.ReadUInt16()
        switch ($machine) { 0x8664 { 'x64' } 0x14C { 'x86' } 0xAA64 { 'ARM64' } default { '0x{0:X}' -f $machine } }
    } finally { $stream.Dispose() }
}

$first = @{}
function Get-Entry([string] $Path, [string] $File, [string] $Processor) {
    $line = $known | Where-Object { $Path -like $_.Pattern } | Select-Object -First 1
    if ($line) { $line.Files++ } else { $problems.Add("$Path isn't in shipped-files.txt") }
    if ($Processor -ne 'x64') { $problems.Add("$Path is for $Processor, not for x64") }
    $hash = Get-Hash $File
    $same = if ($first.ContainsKey($hash)) { $first[$hash] } else { $first[$hash] = $Path; '' }
    $signature = Get-AuthenticodeSignature -LiteralPath $File
    # Anything but "not signed" and "valid" means that somebody changed a signed file.
    if ($signature.Status -notin 'NotSigned', 'Valid') { $problems.Add("$Path has a bad signature: $($signature.Status)") }
    $part = if ($line) { $parts[$line.Part] } else { @{ Version = ''; Source = ''; Hash = ''; Patches = 0; KeptIn = '' } }
    [pscustomobject][ordered]@{
        Path = $Path
        What = if ($line) { $line.What } else { '' }
        Part = if ($line) { $line.Part } else { '' }
        Version = $part.Version
        Source = $part.Source
        SourceSha256 = $part.Hash
        OurPatches = $part.Patches
        AlsoContains = if ($line) { @($line.Also | ForEach-Object { "$_ $($parts[$_].Version)" }) -join ', ' } else { '' }
        Processor = $Processor
        Bytes = (Get-Item -LiteralPath $File).Length
        SameFileAs = $same
        Signature = [string] $signature.Status
        SignedBy = if ($signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { '' }
        TimeStampBy = if ($signature.TimeStamperCertificate) { $signature.TimeStamperCertificate.Subject } else { '' }
        Sha256 = $hash
        KeptIn = $part.KeptIn
    }
}

$list = @(
    # The folders are separated by / so that the list reads like the one in the repository.
    $paths = [string[]] @(Get-ChildItem $Folder -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($Folder.Length + 1).Replace('\', '/') })
    # The same order in every language and version of PowerShell.
    [Array]::Sort($paths, [StringComparer]::Ordinal)
    foreach ($path in $paths) {
        $processor = Get-Processor "$Folder\$path"
        if ($processor) { Get-Entry $path "$Folder\$path" $processor }
    }
    if ($Setup) { Get-Entry 'setup.exe' $Setup (Get-Processor $Setup) }
    if ($Uninstaller) { Get-Entry 'unins000.exe' $Uninstaller (Get-Processor $Uninstaller) }
)
$left = @(if (-not $Setup) { 'setup.exe' }; if (-not $Uninstaller) { 'unins000.exe' })
foreach ($line in $known | Where-Object { $_.Files -eq 0 -and $_.Pattern -notin $left }) {
    $problems.Add("$($line.Pattern) is in shipped-files.txt, but there is no such file")
}

# --- Results ------------------------------------------------------------------
# Windows PowerShell writes the type into the first line.
[IO.File]::WriteAllLines("$Out\files.csv", [string[]] @($list | ConvertTo-Csv | Where-Object { -not $_.StartsWith('#TYPE') }))
$different = @($list | Where-Object { -not $_.SameFileAs })
$signed = @($different | Where-Object { $_.Signature -eq 'Valid' })
$total = "$($list.Count) programs and DLLs, $($different.Count) of them different, $($signed.Count) of those signed"

$head = @("### Shipped files: $total", '')
$head += '| Part | Version | Our patches | Files | Different files | MB |', '|---|---|---:|---:|---:|---:|'
$head += $list | Group-Object Part | Sort-Object Name | ForEach-Object {
    $own = @($_.Group | Where-Object { -not $_.SameFileAs })
    $bytes = 0
    $own | ForEach-Object { $bytes += $_.Bytes }
    $size = ($bytes / 1MB).ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)
    "| $($_.Name) | $($_.Group[0].Version) | $($_.Group[0].OurPatches) | $($_.Count) | $($own.Count) | $size |"
}
if ($Archive) { $head += '', '| Archive | SHA-256 |', '|---|---|' }
foreach ($file in $Archive) { $head += "| $(Split-Path $file -Leaf) | ``$(Get-Hash $file)`` |" }
if ($problems) { $head += '', '**Problems:**', '' }
$head += $problems | ForEach-Object { "- $_" }

$rows = @('', '| File | What it is | Built from | Also contains | Same file as | Signature | SHA-256 |', '|---|---|---|---|---|---|---|')
$rows += $list | ForEach-Object {
    $by = if ($_.SignedBy) { "$($_.Signature): $($_.SignedBy)" } else { $_.Signature }
    "| ``$($_.Path)`` | $($_.What) | $($_.Part) $($_.Version) | $($_.AlsoContains) | $($_.SameFileAs) | $($by -replace '\|', '\|') | ``$($_.Sha256)`` |"
}
[IO.File]::WriteAllLines("$Out\files.md", [string[]] ($head + $rows))
if ($Summary) { [IO.File]::AppendAllLines($Summary, [string[]] ($head + '')) }

$problems | ForEach-Object { Write-Host "[FAIL] $_" }
Write-Host $total
exit [int]($problems.Count -gt 0)
