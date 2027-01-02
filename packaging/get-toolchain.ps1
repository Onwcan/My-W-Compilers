#Requires -Version 7
<#
.SYNOPSIS
  Gets the finished toolchain that make-zip.ps1 needs, as a mingw64 folder.

.DESCRIPTION
  Takes it from the newest successful run of "toolchain (Linux cross build)". GitHub
  deletes the files of a run after 14 days; then it comes from our newest release, whose
  zip contains the whole toolchain. Warns if toolchain/ has changed since it was built.
  Needs git and the GitHub CLI (gh).

.PARAMETER Out
  A new folder. Gets the mingw64 folder.

.PARAMETER Branch
  The branch whose toolchain builds count.

.PARAMETER Release
  For a release: an old toolchain is an error, not only a warning.

.PARAMETER FromRelease
  Use the newest release even if a run still has its files.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Out,
    [string] $Branch = 'main',
    [switch] $Release,
    [switch] $FromRelease
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$tar = "$env:SystemRoot\System32\tar.exe"
$build = '"toolchain (Linux cross build)"'
if (Test-Path $Out) { throw "$Out is there already" }
$Out = (New-Item -ItemType Directory $Out).FullName
$toolchain = "$Out\mingw64"
$download = "$Out\download"

# A failed request must stop the script. It doesn't mean that there is no toolchain.
function Invoke-Gh {
    $result = gh @args
    if ($LASTEXITCODE -ne 0) { throw "gh $($args[0]) $($args[1]) failed with exit code $LASTEXITCODE" }
    $result
}

function Expand-Zip([string] $Zip, [string[]] $Only = @()) {
    & $tar -xf $Zip -C $Out @Only
    if ($LASTEXITCODE -ne 0) { throw "can't unpack $Zip" }
}

Push-Location (Split-Path $PSScriptRoot)
try {
    $run = $null
    if (-not $FromRelease) {
        $run = Invoke-Gh run list --workflow toolchain-cross.yml --branch $Branch --event workflow_dispatch --status success --limit 1 --json databaseId --jq '.[].databaseId'
    }
    if ($run) {
        $kept = Invoke-Gh api "repos/{owner}/{repo}/actions/runs/$run/artifacts?name=toolchain-cross" --jq 'any(.artifacts[]; .expired | not)'
        if ($kept -ne 'true') {
            "GitHub has deleted the toolchain of run $run (it keeps it for 14 days)."
            $run = $null
        }
    }

    if ($run) {
        $source = "run $run"
        Invoke-Gh run download $run --name toolchain-cross --dir $download
        Expand-Zip "$download\mywc-toolchain-cross.zip"
    } else {
        $tag = Invoke-Gh api 'repos/{owner}/{repo}/releases' --jq '[.[] | select(.draft | not) | select(any(.assets[]; .name | test("^My_W_Compilers-.*-x64[.]zip$")))][0].tag_name // ""'
        if (-not $tag) { throw "There is no finished toolchain, neither in a run nor in a release. Start $build first." }
        $source = "release $tag"
        Invoke-Gh release download $tag --pattern 'My_W_Compilers-*-x64.zip' --dir $download
        Expand-Zip (Get-Item "$download\*.zip").FullName 'My_W_Compilers/toolchain'
        Move-Item "$Out\My_W_Compilers\toolchain" $toolchain
        Remove-Item "$Out\My_W_Compilers"
    }
    Remove-Item -Recurse $download

    $commit = [regex]::Match((Get-Content -Raw "$toolchain\share\mywc\toolchain-info.txt"), '(?m)^git commit:\s+([0-9a-f]{40,64})\s*$').Groups[1].Value
    if (-not $commit) { throw "The toolchain of $source doesn't say which commit it was built from." }
    "Toolchain from $source, built from commit $commit"

    # Does it have everything that this commit has? These three don't go into it.
    $other = '^toolchain/(README\.md|build-native\.sh|test)$'
    $built = Invoke-Gh api "repos/{owner}/{repo}/contents/toolchain?ref=$commit" --jq '.[] | "\(.sha) \(.path)"'
    $here = git ls-tree --format='%(objectname) %(path)' HEAD toolchain/
    if ($LASTEXITCODE -ne 0) { throw "git can't list the toolchain folder" }
    $changed = @(Compare-Object $built $here | ForEach-Object { ($_.InputObject -split ' ', 2)[1] } | Where-Object { $_ -notmatch $other } | Sort-Object -Unique)
    if ($changed) {
        $text = "The toolchain of $source is older than the changes in $($changed -join ', ')"
        # The source code of a release has to be the one that its programs were built from.
        if ($Release) { throw "$text. Start $build, and make the release when it is green." }
        $text += ', so tests that need them fail. '
        $text += if ($FromRelease) { 'This run was told to take the toolchain from a release. Start it again without that, and it takes the newest build.' }
        else { "Start $build. When it is green, the mywc workflow runs again by itself." }
        "::warning title=Old toolchain::$text"
        if ($env:GITHUB_STEP_SUMMARY) { "**Old toolchain:** $text`n" >> $env:GITHUB_STEP_SUMMARY }
    }
} finally {
    Pop-Location
}
