<#
.SYNOPSIS
  Measures how long mywc and gcc take, and writes down on what kind of PC.

.DESCRIPTION
  Each measure compares things that do the same work on the same PC: mywc next to its own gcc
  with the same options, and one version of My_W_Compilers next to another. After 3 rounds that
  don't count, every round runs all commands in a new random order. The report has the median,
  the 95th percentile and the spread, and for each pair the difference with its 95% confidence
  interval. If that interval contains 0, there is no winner.

  Times from two different PCs, or from two runs of GitHub's PCs, can't be compared.
  Works in Windows PowerShell 5.1 and PowerShell 7. The results name no user and no folder.

.PARAMETER Install
  One or more My_W_Compilers folders.

.PARAMETER Out
  Gets raw.csv (every single time), conditions.json and report.md.

.PARAMETER Only
  Runs only the measures with such a name, for example "compile*".

.EXAMPLE
  .\benchmarks\measure.ps1 -Install C:\new\My_W_Compilers, C:\old\My_W_Compilers -Out C:\t\times
#>
param(
    [Parameter(Mandatory = $true)] [string[]] $Install,
    [Parameter(Mandatory = $true)] [string] $Out,
    [int] $Runs = 30,
    [int] $WarmUps = 3,
    [int] $Seed = 1,
    [string] $Only = '*',
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$culture = [Globalization.CultureInfo]::InvariantCulture
$Out = (New-Item -ItemType Directory -Force $Out).FullName
$work = (New-Item -ItemType Directory "$Out\work").FullName
Copy-Item "$PSScriptRoot\src\*" $work
$env:TMP = $env:TEMP = (New-Item -ItemType Directory "$work\tmp").FullName
$env:LOCALAPPDATA = (New-Item -ItemType Directory "$work\app data").FullName
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
# "Is there a new version?" would go into the times.
New-Item -ItemType Directory "$env:LOCALAPPDATA\My_W_Compilers" | Out-Null
[IO.File]::WriteAllText("$env:LOCALAPPDATA\My_W_Compilers\update-check-off", '')

function Start-Tool([string] $Exe, [string] $Arguments) {
    $info = New-Object Diagnostics.ProcessStartInfo $Exe, $Arguments
    $info.WorkingDirectory = $work
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $p = [Diagnostics.Process]::Start($info)
    $err = $p.StandardError.ReadToEndAsync()
    $text = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    $ms = $clock.Elapsed.TotalMilliseconds
    [pscustomobject]@{ Ms = $ms; Exit = $p.ExitCode; Text = $text; Err = $err.Result }
}

# --- The PC -------------------------------------------------------------------
# What can't be found out is written down as such, never left out.
function Get-Fact([scriptblock] $How) {
    try { $found = & $How; if ("$found") { "$found" } else { 'unknown' } } catch { 'unknown' }
}
$windows = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$conditions = [ordered]@{
    'Date' = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm', $culture) + ' UTC'
    'Windows' = Get-Fact { "$((Get-CimInstance Win32_OperatingSystem).Caption) $($windows.CurrentBuild).$($windows.UBR)" }
    'Processor' = Get-Fact { $c = @(Get-CimInstance Win32_Processor)[0]; "$($c.Name.Trim()), $($c.NumberOfCores) cores, $([Environment]::ProcessorCount) threads" }
    'Memory' = Get-Fact { "$([math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)) GB" }
    'Drive' = Get-Fact { $v = Get-Volume -FilePath $work; $d = $v | Get-Partition | Get-Disk | Get-PhysicalDisk; "$($d.MediaType) ($($d.BusType)), $($v.FileSystemType)" }
    'Power plan' = Get-Fact { [regex]::Match("$(powercfg /getactivescheme)", '\((.+)\)').Groups[1].Value }
    'Defender' = Get-Fact { $m = Get-MpComputerStatus; "real-time protection $(if ($m.RealTimeProtectionEnabled) { 'on' } else { 'off' })" }
    'Smart App Control' = Get-Fact { @('off', 'on', 'evaluation')[(Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy').VerifiedAndReputablePolicyState] }
    'PowerShell' = "$($PSVersionTable.PSVersion)"
    'Rounds' = "$WarmUps that don't count, then $Runs; seed $Seed"
}

# --- What gets measured -------------------------------------------------------
$tools = foreach ($folder in $Install) {
    $folder = (Resolve-Path $folder).Path.TrimEnd('\')
    $version = [regex]::Match("$((Get-Item "$folder\bin\mywc.exe").VersionInfo.ProductVersion)", '^[\d.]+').Value
    if (-not $version) { $version = 'without a version' }
    $gcc = (Start-Tool "$folder\toolchain\bin\gcc.exe" '-dumpfullversion').Text.Trim()
    [pscustomobject]@{ Folder = $folder; Label = "mywc $version"; Gcc = "gcc $gcc of $version" }
}
if (@($tools | Group-Object Label).Count -ne @($tools).Count) { throw 'two of these folders have the same version' }
$conditions['Tools'] = ($tools | ForEach-Object { "$($_.Label) with $($_.Gcc)" }) -join '; '

# mywc adds these itself, so gcc gets them too. Then only the front-end is different.
$define = '-D__USE_MINGW_ANSI_STDIO=1'
$measures = @(
    @{ Name = 'compile a C file'; Gcc = "$define -O2 -c small.c -o {0}.o"; Mywc = '-O2 -c small.c -o {0}.o' }
    @{ Name = 'compile a C++ file'; Gcc = "$define -O2 -c small.cpp -o {0}.o"; Mywc = '-O2 -c small.cpp -o {0}.o'; Cpp = $true }
    @{ Name = 'build a C program'; Gcc = "-static $define `"-specs={1}\mywc.specs`" `"-B{1}\utf8\\`" -O2 small.c -o {0}.exe"; Mywc = '-O2 small.c -o {0}.exe' }
    # Not next to gcc: it has no such command.
    @{ Name = 'mywc run, nothing changed'; Mywc = 'run small.c'; Expect = 'small 5050' }
) | Where-Object { $_.Name -like $Only }
if (-not $measures) { throw "there is no measure like $Only" }
$commands = foreach ($measure in $measures) {
    foreach ($tool in $tools) {
        $name = "m$([array]::IndexOf(@($measures), $measure))-$([array]::IndexOf(@($tools), $tool))"
        $cpp = $measure.ContainsKey('Cpp')
        $expect = if ($measure.ContainsKey('Expect')) { $measure.Expect } else { '' }
        if ($measure.ContainsKey('Gcc')) {
            [pscustomobject]@{ Measure = $measure.Name; Tool = $tool.Gcc; Exe = "$($tool.Folder)\toolchain\bin\$(if ($cpp) { 'g++' } else { 'gcc' }).exe"
                Arguments = $measure.Gcc -f "$name-gcc", "$($tool.Folder)\share\link"; Expect = $expect }
        }
        [pscustomobject]@{ Measure = $measure.Name; Tool = $tool.Label; Exe = "$($tool.Folder)\bin\$(if ($cpp) { 'mywcpp' } else { 'mywc' }).exe"
            Arguments = $measure.Mywc -f "$name-mywc"; Expect = $expect }
    }
}

# --- Measuring ----------------------------------------------------------------
$random = New-Object Random $Seed
$raw = New-Object System.Collections.Generic.List[object]
for ($round = 1 - $WarmUps; $round -le $Runs; $round++) {
    $place = 0
    foreach ($command in $commands | Sort-Object { $random.Next() }) {
        $r = Start-Tool $command.Exe $command.Arguments
        # A wrong result never becomes a time.
        if ($r.Exit -ne 0 -or -not $r.Text.Contains($command.Expect)) { throw "$($command.Tool), $($command.Measure): exit $($r.Exit) $($r.Text) $($r.Err)" }
        $place++
        if ($round -gt 0) {
            $raw.Add([pscustomobject][ordered]@{ Measure = $command.Measure; Tool = $command.Tool; Round = $round; Place = $place; Ms = $r.Ms.ToString('0.00', $culture) })
        }
    }
}

# --- Results ------------------------------------------------------------------
function Get-Times([string] $Measure, [string] $Tool) {
    ,[double[]] @($raw | Where-Object { $_.Measure -eq $Measure -and $_.Tool -eq $Tool } | Sort-Object Round | ForEach-Object { [double]::Parse($_.Ms, $culture) })
}
# Between two times if it has to: the median of 1 and 2 is 1.5.
function Get-Percentile([double[]] $Times, [double] $Part) {
    $sorted = [double[]] ($Times | Sort-Object)
    $at = $Part * ($sorted.Count - 1)
    $low = [int] [math]::Floor($at)
    $high = [math]::Min($low + 1, $sorted.Count - 1)
    $sorted[$low] + ($at - $low) * ($sorted[$high] - $sorted[$low])
}
function Get-Deviation([double[]] $Times) {
    $mean = ($Times | Measure-Object -Average).Average
    $sum = 0.0
    foreach ($t in $Times) { $sum += ($t - $mean) * ($t - $mean) }
    [math]::Sqrt($sum / ($Times.Count - 1))
}
function Format-Ms([double] $Ms) { $Ms.ToString('0.0', $culture) }

$lines = @('### Times', '', '| Measure | Tool | Median | 95th percentile | Standard deviation |', '|---|---|---:|---:|---:|')
$pairs = @('', '| Measure | Pair | Median difference | Mean difference, 95% confidence | 95th percentile of the difference | Result |', '|---|---|---:|---:|---:|---|')
foreach ($measure in $measures) {
    $names = @($commands | Where-Object { $_.Measure -eq $measure.Name } | ForEach-Object { $_.Tool })
    foreach ($name in $names) {
        $times = Get-Times $measure.Name $name
        $lines += "| $($measure.Name) | $name | $(Format-Ms (Get-Percentile $times 0.5)) ms | $(Format-Ms (Get-Percentile $times 0.95)) ms | $(Format-Ms (Get-Deviation $times)) ms |"
    }
    $compare = @(
        foreach ($tool in $tools) { if ($names -contains $tool.Gcc) { , @($tool.Label, $tool.Gcc) } }
        foreach ($tool in @($tools) | Select-Object -Skip 1) { , @(@($tools)[0].Label, $tool.Label) }
    )
    foreach ($pair in $compare) {
        $a = Get-Times $measure.Name $pair[0]
        $b = Get-Times $measure.Name $pair[1]
        $difference = [double[]] @(for ($i = 0; $i -lt $a.Count; $i++) { $a[$i] - $b[$i] })
        $mean = ($difference | Measure-Object -Average).Average
        # Student's t for 95%, close enough from 10 rounds on.
        $margin = (1.96 + 2.4 / ($difference.Count - 1)) * (Get-Deviation $difference) / [math]::Sqrt($difference.Count)
        $result = if ([math]::Abs($mean) -le $margin) { 'no clear difference' } elseif ($mean -gt 0) { "$($pair[1]) is faster" } else { "$($pair[0]) is faster" }
        $pairs += "| $($measure.Name) | $($pair[0]) - $($pair[1]) | $(Format-Ms (Get-Percentile $difference 0.5)) ms | $(Format-Ms ($mean)) $([char]0xB1) $(Format-Ms $margin) ms | $(Format-Ms (Get-Percentile $difference 0.95)) ms | $result |"
    }
}
$lines += $pairs + '' + '| Conditions | |' + '|---|---|'
$lines += $conditions.Keys | ForEach-Object { "| $_ | $($conditions[$_]) |" }
[IO.File]::WriteAllLines("$Out\report.md", [string[]] $lines)
[IO.File]::WriteAllText("$Out\conditions.json", ($conditions | ConvertTo-Json))
[IO.File]::WriteAllLines("$Out\raw.csv", [string[]] @($raw | ConvertTo-Csv | Where-Object { -not $_.StartsWith('#TYPE') }))
if ($Summary) { [IO.File]::AppendAllLines($Summary, [string[]] ($lines + '')) }
$lines | ForEach-Object { Write-Host $_ }
