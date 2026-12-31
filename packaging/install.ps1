<#
.SYNOPSIS
  Makes the commands mywc and mywcpp work in every folder.

.DESCRIPTION
  Puts the bin folder next to this script in front of your PATH. It changes nothing else, and
  it needs no administrator. If you move the My_W_Compilers folder, run this with -Remove
  before and without it afterwards.

.PARAMETER Gcc
  Puts gcc, g++, gdb and make on PATH too. mywc doesn't need that. Without -Gcc, they are
  taken out of PATH again.

.PARAMETER Remove
  Takes everything that this script added out of PATH again.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File C:\My_W_Compilers\install.ps1
#>
param([switch] $Gcc, [switch] $Remove)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$bin = Join-Path $PSScriptRoot 'bin'
$tools = Join-Path $PSScriptRoot 'toolchain\bin'
if (-not $Remove -and -not (Test-Path (Join-Path $bin 'mywc.exe'))) {
    throw "mywc.exe isn't in $bin. Unpack the whole zip first and keep its folders together."
}

# Everything else on PATH stays exactly as it is, and so does a folder that is there already.
function Set-OnPath([string] $Path, [string] $Folder, [bool] $Wanted) {
    $entries = $Path.Split(';')
    $rest = @($entries | Where-Object { $_.TrimEnd('\') -ne $Folder })
    if (($rest.Count -lt $entries.Count) -eq $Wanted) { return $Path }
    if (-not $Wanted) { return $rest -join ';' }
    if ($Path) { "$Folder;$Path" } else { $Folder }
}

# Not with SetEnvironmentVariable: that would fill in %NAMES% in the other entries.
$key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
try {
    $old = [string] $key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
    $kind = if ($key.GetValueNames() -contains 'Path') { $key.GetValueKind('Path') } else { 'String' }
    $new = Set-OnPath $old $tools ($Gcc -and -not $Remove)
    $new = Set-OnPath $new $bin (-not $Remove)
    if ($new -ne $old) {
        if ($new) { $key.SetValue('Path', $new, $kind) } else { $key.DeleteValue('Path') }
    }
} finally { $key.Close() }

# The first folder of a PATH that has this program.
function Find-First([string] $Path, [string] $Program) {
    foreach ($entry in $Path.Split(';')) {
        $folder = $entry.Trim().Trim('"').TrimEnd('\')
        if ($folder -match '^([A-Za-z]:|\\\\)' -and [IO.File]::Exists("$folder\$Program")) { return $folder }
    }
}
# This deletes a variable that doesn't exist, and tells all programs that something changed. With
# $null, PowerShell 7.5 and newer would make an empty variable.
[Environment]::SetEnvironmentVariable('MYWC_NO_SUCH_VARIABLE', [NullString]::Value, 'User')

if ($Remove) {
    'My_W_Compilers is not on PATH anymore. To remove it completely, delete these two folders:'
    "  $PSScriptRoot"
    "  $env:LOCALAPPDATA\My_W_Compilers"
} else {
    if ($Gcc) {
        # Windows searches the PATH of the whole PC before the PATH of a user.
        $system = [string] [Environment]::GetEnvironmentVariable('Path', 'Machine')
        $others = @(foreach ($name in 'gcc', 'g++', 'gdb', 'make') {
                $folder = Find-First $system "$name.exe"
                if ($folder) { "  ${name}: $folder" }
            })
        if ($others) {
            'These commands still start other programs, because Windows searches the PATH of the'
            'whole PC before yours:'
            $others
            'mywc and mywcpp always use their own GCC.'
        }
    }
    "Done. Open a new terminal, then try: mywc doctor"
}
