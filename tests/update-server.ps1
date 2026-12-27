<#
.SYNOPSIS
  Takes the place of GitHub in the tests of "mywc update" and "mywc tools".

.DESCRIPTION
  Answers only on this PC (127.0.0.1) and stops by itself after 15 minutes. Paths that end
  with .exe or .zip get the installer, all others the list of releases.

.PARAMETER Folder
  The list of releases is releases.json in there, and the installer setup.exe. Gets port.txt
  with the number of the port, and requests.txt with everything that was asked.
#>
param([Parameter(Mandatory = $true)] [string] $Folder)

$ErrorActionPreference = 'Stop'
$listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
$listener.Start()
[IO.File]::WriteAllText("$Folder\requests.txt", '')
[IO.File]::WriteAllText("$Folder\port.txt", "$($listener.LocalEndpoint.Port)")
$end = (Get-Date).AddMinutes(15)
while ((Get-Date) -lt $end) {
    if (-not $listener.Pending()) { Start-Sleep -Milliseconds 20; continue }
    $client = $listener.AcceptTcpClient()
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        $reader = New-Object IO.StreamReader $stream
        $request = @(while ($line = $reader.ReadLine()) { $line })
        [IO.File]::AppendAllText("$Folder\requests.txt", ($request -join "`n") + "`n`n")
        $name = if ($request[0] -match '^GET \S+\.(exe|zip) ') { 'setup.exe' } else { 'releases.json' }
        $file = [IO.File]::OpenRead("$Folder\$name")
        try {
            $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: $($file.Length)`r`nConnection: close`r`n`r`n")
            $stream.Write($head, 0, $head.Length)
            $file.CopyTo($stream)
        } finally { $file.Close() }
    } catch {
        [IO.File]::AppendAllText("$Folder\requests.txt", "error: $_`n`n")
    } finally { $client.Close() }
}
