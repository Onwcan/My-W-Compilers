<#
.SYNOPSIS
  A server for time stamps (RFC 3161), for the tests of signing. openssl does the work.

.DESCRIPTION
  Answers only on this PC (127.0.0.1) and stops by itself after 10 minutes.

.PARAMETER Folder
  A new folder for its certificate. Gets port.txt with the number of the port.

.PARAMETER OpenSsl
  openssl.exe, for example the one that comes with Git for Windows.
#>
param(
    [Parameter(Mandatory = $true)] [string] $Folder,
    [Parameter(Mandatory = $true)] [string] $OpenSsl
)

$ErrorActionPreference = 'Stop'
$Folder = (New-Item -ItemType Directory -Force $Folder).FullName
Set-Location $Folder
[IO.File]::WriteAllText("$Folder\serial", '01')
[IO.File]::WriteAllText("$Folder\openssl.cnf", @'
[tsa]
default_tsa = server
[server]
serial = serial
signer_digest = sha256
default_policy = 1.2.3.4
digests = sha256
ess_cert_id_alg = sha256
[req]
distinguished_name = name
[name]
'@)
function Invoke-OpenSsl {
    $ErrorActionPreference = 'Continue' # it writes its progress to the error output
    $text = & $OpenSsl @args 2>&1 | Out-String
    if ($LASTEXITCODE) { throw "openssl $($args[0]): $text" }
}
Invoke-OpenSsl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 2 -config openssl.cnf `
    -subj '/CN=mywc test time' -addext 'extendedKeyUsage=critical,timeStamping' -addext 'keyUsage=critical,digitalSignature'

$listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
$listener.Start()
[IO.File]::WriteAllText("$Folder\port.txt", "$($listener.LocalEndpoint.Port)")
$end = (Get-Date).AddMinutes(10)
while ((Get-Date) -lt $end) {
    if (-not $listener.Pending()) { Start-Sleep -Milliseconds 20; continue }
    $client = $listener.AcceptTcpClient()
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        $head = ''
        while (-not $head.EndsWith("`r`n`r`n")) {
            $byte = $stream.ReadByte()
            if ($byte -lt 0) { throw 'the request ended early' }
            $head += [char] $byte
        }
        if ($head -notmatch '(?i)Content-Length: *(\d+)') { throw 'no length' }
        $question = New-Object byte[] ([int] $Matches[1])
        for ($at = 0; $at -lt $question.Length; $at += $read) {
            $read = $stream.Read($question, $at, $question.Length - $at)
            if ($read -le 0) { throw 'the question ended early' }
        }
        [IO.File]::WriteAllBytes("$Folder\question", $question)
        Invoke-OpenSsl ts -reply -queryfile question -signer cert.pem -inkey key.pem -out answer -config openssl.cnf
        $answer = [IO.File]::ReadAllBytes("$Folder\answer")
        $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/timestamp-reply`r`nContent-Length: $($answer.Length)`r`nConnection: close`r`n`r`n")
        $stream.Write($head, 0, $head.Length)
        $stream.Write($answer, 0, $answer.Length)
    } catch {
        [IO.File]::AppendAllText("$Folder\errors.txt", "$_`n")
    } finally { $client.Close() }
}
