<#
.SYNOPSIS
  Tests "mywc sign": builds signed with certificates that this script makes.

.DESCRIPTION
  Only for CI: it puts self-signed certificates into the certificate store of the current
  user, and takes them out at the end. No PC trusts them, so this shows that the signatures
  are right, but not what Smart App Control says. No window opens. Exits with 1 if a test
  fails. Works in Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Install
  The My_W_Compilers folder from the zip.

.PARAMETER Work
  Gets the programs that the tests build.

.PARAMETER Summary
  A Markdown file for the results. Default: the summary of the GitHub Actions run, if any.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Install,
    [Parameter(Mandatory = $true)] [string] $Work,
    [string] $Summary = $env:GITHUB_STEP_SUMMARY
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
if (-not $env:CI) { throw 'This test changes the certificate store of the user, so it runs only in CI.' }

$mywc = (Resolve-Path (Join-Path $Install 'bin\mywc.exe')).Path
$Work = (New-Item -ItemType Directory -Force (Join-Path $Work 'my programs')).FullName
Copy-Item "$PSScriptRoot\src\*" $Work
Set-Location $Work
$env:LOCALAPPDATA = (New-Item -ItemType Directory "$Work\app data").FullName

$results = New-Object System.Collections.Generic.List[object]
function Add-Result([string] $Name, [bool] $Pass, [string] $Detail) {
    $Detail = ($Detail -replace '\s+', ' ').Trim()
    if ($Detail.Length -gt 500) { $Detail = $Detail.Substring(0, 500) + '...' }
    $results.Add([pscustomobject]@{ Test = $Name; Pass = $Pass; Detail = $Detail })
    Write-Host ('[{0}] {1}: {2}' -f $(if ($Pass) { 'PASS' } else { 'FAIL' }), $Name, $Detail)
}

function Invoke-Mywc {
    $ErrorActionPreference = 'Continue'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $text = (& $mywc @args 2>&1 | ForEach-Object { "$_" }) -join "`n"
    [pscustomobject]@{ Exit = $LASTEXITCODE; Text = $text; Show = "exit $LASTEXITCODE, $($clock.ElapsedMilliseconds) ms: $text" }
}
function Test-Mywc([string] $Name, [int] $Exit, [string[]] $Has, [string[]] $Arguments) {
    $r = Invoke-Mywc @Arguments
    $missing = @($Has | Where-Object { -not $r.Text.Contains($_) })
    Add-Result $Name ($r.Exit -eq $Exit -and $missing.Count -eq 0) "$($r.Show)$(if ($missing) { " MISSING: $($missing -join ' | ')" })"
}

# "UnknownError" means here: the signature fits the file, but nobody trusts the certificate.
function Get-Signer([string] $File) {
    $s = Get-AuthenticodeSignature -LiteralPath (Join-Path $Work $File)
    $stamp = if ($s.TimeStamperCertificate) { "; time stamp of $($s.TimeStamperCertificate.Subject)" } else { '' }
    if ($s.Status -eq 'NotSigned') { 'not signed' }
    elseif (@('Valid', 'UnknownError', 'NotTrusted') -contains "$($s.Status)") { "$($s.SignerCertificate.Subject)$stamp" }
    else { "$($s.Status)" }
}
function Test-Build([string] $Name, [string[]] $Arguments, [string] $File, [string] $Signer) {
    $r = Invoke-Mywc @Arguments
    $now = if (Test-Path $File) { Get-Signer $File } else { 'no file' }
    Add-Result $Name ($r.Exit -eq 0 -and $now -ceq $Signer) "$($r.Show); signer: $now$(if ($now -cne $Signer) { "; expected: $Signer" })"
}

$made = New-Object System.Collections.Generic.List[string]
function New-TestCertificate([string] $Name, [hashtable] $More = @{}) {
    $all = @{ Subject = "CN=mywc test $Name"; CertStoreLocation = 'Cert:\CurrentUser\My'; Type = 'CodeSigningCert' }
    foreach ($key in $More.Keys) { $all[$key] = $More[$key] }
    $certificate = New-SelfSignedCertificate @all
    $made.Add($certificate.Thumbprint)
    $certificate.Thumbprint
}
function Remove-TestCertificate([string] $Thumbprint) {
    # Windows puts a public copy into the store "CA" too.
    foreach ($store in 'My', 'CA') {
        $path = "Cert:\CurrentUser\$store\$Thumbprint"
        if (Test-Path $path) { Remove-Item $path }
    }
}

$server = $null
try {
    # --- Without a certificate ------------------------------------------------
    $null = New-TestCertificate 'web' @{ Type = 'SSLServerAuthentication' }
    Test-Mywc 'no certificate' 0 @('There is no certificate for signing programs') @('sign')
    Test-Mywc 'no certificate: sign on' 1 @('there is no valid certificate') @('sign', 'on')
    Test-Mywc 'a time stamp needs a signature' 1 @('mywc sign on') @('hello.c', '--mywc-timestamp=http://127.0.0.1:9/')

    # --- Signing builds -------------------------------------------------------
    $old = New-TestCertificate 'old' @{ NotBefore = (Get-Date).AddDays(-9); NotAfter = (Get-Date).AddDays(-2) }
    $rsa = New-TestCertificate 'rsa'
    Test-Mywc 'shows the certificates' 0 @("doesn't sign", $rsa, 'mywc test rsa, self-signed', $old, 'expired on') @('sign')
    Test-Build 'not signed before "sign on"' @('hello.c', '-o', 'before') 'before.exe' 'not signed'
    Test-Mywc 'an expired certificate' 1 @('was valid only until') @('sign', 'on', $old)
    Test-Mywc 'sign on' 0 @('with the certificate of', 'mywc test rsa', 'self-signed') @('sign', 'on')
    Test-Build 'C' @('hello.c', '-o', 'hello') 'hello.exe' 'CN=mywc test rsa'
    $text = "$(& .\hello.exe)"
    Add-Result 'the signed program runs' ($text.Contains('hello from C')) $text
    Test-Build 'C++, built again over a signed file' @('hello.cpp', '-g', '-O2', '-ohello.exe') 'hello.exe' 'CN=mywc test rsa'
    [IO.File]::WriteAllText("$Work\part.c", 'int part(void) { return 1; }')
    Test-Build 'a DLL' @('-shared', 'part.c', '-o', 'part.dll') 'part.dll' 'CN=mywc test rsa'
    Test-Mywc 'only compiling' 0 @() @('-c', 'hello.c', '-o', 'hello.o')
    Test-Build 'then linking, without -o' @('hello.o') 'a.exe' 'CN=mywc test rsa'
    Test-Build '--mywc-no-sign' @('hello.c', '-o', 'without', '--mywc-no-sign') 'without.exe' 'not signed'
    $bytes = [IO.File]::ReadAllBytes("$Work\hello.exe")
    $bytes[1500] = $bytes[1500] -bxor 1
    [IO.File]::WriteAllBytes("$Work\changed.exe", $bytes)
    Add-Result 'a changed file is noticed' ((Get-Signer 'changed.exe') -eq 'HashMismatch') (Get-Signer 'changed.exe')
    Test-Mywc 'run: works, and takes no time stamp' 1 @('for programs that you share') @('run', 'hello.c', '--mywc-timestamp=http://127.0.0.1:9/')
    $r = Invoke-Mywc run hello.c
    $exe = @(Get-ChildItem "$env:LOCALAPPDATA\My_W_Compilers\cache" -Recurse -Filter 'hello.exe')
    $signed = if ($exe.Count -eq 1) { "$((Get-AuthenticodeSignature -LiteralPath $exe[0].FullName).Status)" } else { "$($exe.Count) programs" }
    # Smart App Control isn't on here.
    Add-Result 'run: not signed without Smart App Control' ($r.Exit -eq 0 -and $signed -eq 'NotSigned') "$($r.Show); $signed"
    Test-Mywc 'doctor' 1 @('mywc signs what it builds with the certificate of mywc test rsa') @('doctor')

    # --- Time stamps ----------------------------------------------------------
    $openssl = @('usr', 'mingw64', 'ucrt64') | ForEach-Object { "$env:ProgramFiles\Git\$_\bin\openssl.exe" } | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $openssl) { throw 'Git for Windows has no openssl.exe here' }
    $clock = "$Work\time stamps"
    $server = Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\timestamp-server.ps1`" -Folder `"$clock`" -OpenSsl `"$openssl`"" -WindowStyle Hidden -PassThru
    for ($i = 0; -not (Test-Path "$clock\port.txt") -and $i -lt 300; $i++) { Start-Sleep -Milliseconds 100 }
    $url = "http://127.0.0.1:$([IO.File]::ReadAllText("$clock\port.txt"))/time"
    Test-Build 'a time stamp' @('hello.c', '-o', 'stamped', "--mywc-timestamp=$url") 'stamped.exe' 'CN=mywc test rsa; time stamp of CN=mywc test time'
    if (Test-Path "$clock\errors.txt") { Write-Host (Get-Content "$clock\errors.txt") }
    Test-Mywc 'no answer from the server' 1 @('is built, but not signed', 'the server for time stamps', '--mywc-no-sign') @('hello.c', '-o', 'unstamped', '--mywc-timestamp=http://127.0.0.1:9/')
    Add-Result 'and the program is there, without a signature' ((Test-Path 'unstamped.exe') -and (Get-Signer 'unstamped.exe') -eq 'not signed') (Get-Signer 'unstamped.exe')

    # --- Another certificate --------------------------------------------------
    $ecc = New-TestCertificate 'ecc' @{ KeyAlgorithm = 'ECDSA_nistP256'; CurveExport = 'CurveName' }
    Test-Mywc 'several certificates: mywc asks which one' 1 @('several certificates', $rsa, $ecc) @('sign', 'on')
    Test-Mywc 'choosing one' 0 @('mywc test ecc') @('sign', 'on', $ecc.Substring(0, 8).ToLower())
    Test-Build 'an ECC key' @('hello.c', '-o', 'hello') 'hello.exe' 'CN=mywc test ecc'

    # --- Projects -------------------------------------------------------------
    # Nothing is linked again here, so only mywc itself can bring the signature up to date.
    Test-Mywc 'CMake and Ninja' 0 @() @('tools', 'install')
    Test-Mywc 'a project' 0 @() @('new', 'app')
    Set-Location "$Work\app"
    $app = 'out\mywc\debug\app.exe'
    function Test-Project([string] $Name, [string[]] $Arguments, [string] $Signer, [string] $Has = 'no work to do', [int] $Exit = 0) {
        $before = if (Test-Path "$Work\app\$app") { (Get-Item "$Work\app\$app").LastWriteTimeUtc.Ticks } else { 0 }
        $r = Invoke-Mywc @Arguments
        $now = Get-Signer "app\$app"
        $changed = $before -ne (Get-Item "$Work\app\$app").LastWriteTimeUtc.Ticks
        Add-Result "project: $Name" ($r.Exit -eq $Exit -and $now -ceq $Signer -and $r.Text.Contains($Has)) "$($r.Show); signer: $now; expected: $Signer; file changed: $changed"
        $changed
    }
    $null = Test-Project 'the chosen certificate' @('build') 'CN=mywc test ecc' 'Linking'
    $changed = Test-Project 'signed already' @('build') 'CN=mywc test ecc'
    Add-Result 'project: no second signature' (-not $changed) "changed: $changed"
    $null = Test-Project 'a time stamp later' @('build', "--mywc-timestamp=$url") 'CN=mywc test ecc; time stamp of CN=mywc test time'
    $changed = Test-Project 'the time stamp stays' @('build') 'CN=mywc test ecc; time stamp of CN=mywc test time'
    Add-Result 'project: no signature for that' (-not $changed) "changed: $changed"
    $null = Test-Project 'no answer from the server' @('build', '--mywc-timestamp=http://127.0.0.1:9/') 'CN=mywc test ecc; time stamp of CN=mywc test time' 'still has its old signature: the server for time stamps' 1
    Test-Mywc 'another certificate' 0 @('mywc test rsa') @('sign', 'on', $rsa)
    $null = Test-Project 'another certificate' @('build') 'CN=mywc test rsa'
    $r = Invoke-Mywc run
    Add-Result 'project: run leaves the signature' ($r.Exit -eq 0 -and $r.Text.Contains('Hello') -and (Get-Signer "app\$app") -eq 'CN=mywc test rsa') "$($r.Show); $(Get-Signer "app\$app")"
    $null = Test-Project '--mywc-no-sign' @('build', '--mywc-no-sign') 'not signed'
    $r = Invoke-Mywc run
    Add-Result 'project: runs without its signature' ($r.Exit -eq 0 -and $r.Text.Contains('Hello')) $r.Show
    $null = Test-Project 'and with a signature again' @('build') 'CN=mywc test rsa'
    # As if the project signs by itself: mywc must not replace that.
    $own = New-TestCertificate 'own'
    $null = Set-AuthenticodeSignature -FilePath "$Work\app\$app" -Certificate (Get-Item "Cert:\CurrentUser\My\$own") -HashAlgorithm SHA256
    $null = Test-Project 'a signature that is not from mywc' @('build') 'CN=mywc test own' "isn't from mywc"
    $null = Test-Project 'it stays' @('build', '--mywc-no-sign') 'CN=mywc test own'
    Set-Location $Work
    Test-Mywc 'back to the other one' 0 @('mywc test ecc') @('sign', 'on', $ecc)

    # --- One of several programs ----------------------------------------------
    # --target changes the signatures of that program and of the DLL that it needs, nothing else.
    $null = New-Item -ItemType Directory "$Work\several"
    Set-Location "$Work\several"
    [IO.File]::WriteAllText("$Work\several\CMakeLists.txt", (@('cmake_minimum_required(VERSION 3.25)', 'project(several LANGUAGES C)',
                'add_library(part SHARED part.c)', 'add_library(alone SHARED part.c)', 'add_library(middle STATIC middle.c)', 'target_link_libraries(middle PRIVATE part)',
                'add_executable(app app.c)', 'target_link_libraries(app PRIVATE middle)', 'add_executable(other app.c)', 'target_link_libraries(other PRIVATE middle)') -join "`n"))
    [IO.File]::WriteAllText("$Work\several\part.c", '__declspec(dllexport) int part(void) { return 7; }')
    [IO.File]::WriteAllText("$Work\several\middle.c", 'int part(void); int middle(void) { return part(); }')
    [IO.File]::WriteAllText("$Work\several\app.c", "#include <stdio.h>`nint middle(void);`nint main(void) { printf(`"value %d\n`", middle()); return 0; }")
    $several = @{ app = 'app.exe'; part = 'libpart.dll'; other = 'other.exe'; alone = 'libalone.dll' }
    # $Signers: whose signature each of them has then. All others must be the same file as before.
    function Test-Target([string] $Name, [string[]] $Arguments, [hashtable] $Signers, [string] $Has = 'no work to do') {
        $state = {
            param([string] $File)
            if (Test-Path $File) { "$((Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash) $((Get-Item $File).LastWriteTimeUtc.Ticks)" }
        }
        $before = @{}
        foreach ($key in $several.Keys) { $before[$key] = & $state "out\mywc\debug\$($several[$key])" }
        $r = Invoke-Mywc @Arguments
        $wrong = @(foreach ($key in $several.Keys) {
                $file = "out\mywc\debug\$($several[$key])"
                if ($Signers.ContainsKey($key)) {
                    $now = Get-Signer "several\$file"
                    if ($now -cne $Signers[$key]) { "${key}: $now, expected: $($Signers[$key])" }
                } elseif ((& $state $file) -ne $before[$key]) { "$key was changed" }
            })
        Add-Result "several programs: $Name" ($r.Exit -eq 0 -and $r.Text.Contains($Has) -and $wrong.Count -eq 0) "$($r.Show); wrong: $($wrong -join ', ')"
    }
    $with = { param([string] $Signer, [string[]] $Keys = @('app', 'part', 'other', 'alone')) $all = @{}; foreach ($key in $Keys) { $all[$key] = $Signer }; $all }
    Test-Target 'all are signed' @('build') (& $with 'CN=mywc test ecc') 'Linking'
    Test-Mywc 'several programs: the certificate for them' 0 @('mywc test rsa') @('sign', 'on', $rsa)
    Test-Target 'another certificate for one' @('build', '--target', 'app') (& $with 'CN=mywc test rsa' 'app', 'part')
    Test-Target 'a time stamp for one' @('build', '--target', 'app', "--mywc-timestamp=$url") (& $with 'CN=mywc test rsa; time stamp of CN=mywc test time' 'app', 'part')
    Test-Target 'one without a signature' @('build', '--target', 'app', '--mywc-no-sign') (& $with 'not signed' 'app', 'part')
    Test-Target 'run changes nothing' @('run', '--target', 'app') @{} 'value 7'
    Test-Target 'the other one' @('build', '--target', 'other') (& $with 'CN=mywc test rsa' 'other', 'part')
    Test-Target 'then all' @('build') (& $with 'CN=mywc test rsa')
    # mywc 0.3.0 noted only the certificate. After a build of one program, the others are still mywc's.
    [IO.File]::WriteAllText("$Work\several\out\mywc\debug\mywc-finished.txt", $rsa)
    Test-Target 'after 0.3.0, one' @('build', '--target', 'app', '--mywc-no-sign') (& $with 'not signed' 'app', 'part')
    Test-Target 'after 0.3.0, all' @('build', '--mywc-no-sign') (& $with 'not signed')
    Set-Location $Work
    Test-Mywc 'and the other certificate again' 0 @('mywc test ecc') @('sign', 'on', $ecc)

    Remove-TestCertificate $ecc
    Test-Mywc 'the certificate is gone' 1 @('hello.exe is built, but not signed', "isn't on this PC now", 'mywc sign off') @('hello.c', '-o', 'hello')
    Test-Mywc 'doctor: the certificate is gone' 1 @("mywc can't sign what it builds") @('doctor')
    Test-Mywc 'sign off' 0 @("doesn't sign") @('sign', 'off')
    Test-Build 'not signed any more' @('hello.c', '-o', 'hello') 'hello.exe' 'not signed'
} catch {
    Add-Result 'the test itself' $false "$_ $($_.ScriptStackTrace)"
} finally {
    if ($server -and -not $server.HasExited) { $server.Kill() }
    foreach ($thumbprint in $made) { Remove-TestCertificate $thumbprint }
}
$left = @(Get-ChildItem Cert:\CurrentUser -Recurse | Where-Object { $_.PSObject.Properties['Subject'] -and $_.Subject -like 'CN=mywc test *' })
Add-Result 'no certificate stays behind' ($left.Count -eq 0) "$($left.Count) left"

$failed = @($results | Where-Object { -not $_.Pass })
$total = "$($results.Count - $failed.Count) of $($results.Count) tests of signing passed"
Write-Host "`n$total"
if ($Summary) {
    $lines = @("### $total", '', '| Test | | Details |', '|---|---|---|')
    $lines += $results | ForEach-Object { "| $($_.Test) | $(if ($_.Pass) { 'pass' } else { '**FAIL**' }) | $($_.Detail -replace '\|', '\|') |" }
    [IO.File]::AppendAllLines($Summary, [string[]] $lines)
}
exit [int]($failed.Count -gt 0)
