# An HTTP server for test-track-save.lua. It serves one file whole, except to two User-Agents: a request for its start
# breaks off after 40 % of it, and the rest is there for "breaks" when asked for again, and never for "gone" (503).
# One request at a time. The test ends it; left alone, it ends by itself.
param(
    [Parameter(Mandatory)][string]$Media,
    [Parameter(Mandatory)][string]$PortFile,
    [int]$Seconds = 90
)

$ErrorActionPreference = 'Stop'
$data = [IO.File]::ReadAllBytes($Media)
$listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
$listener.Start()
[IO.File]::WriteAllText($PortFile, "$($listener.LocalEndpoint.Port)")
$end = [DateTime]::UtcNow.AddSeconds($Seconds)

while ([DateTime]::UtcNow -lt $end) {
    if (-not $listener.Pending()) {
        Start-Sleep -Milliseconds 20
        continue
    }
    $client = $listener.AcceptTcpClient()
    try {
        $client.ReceiveTimeout = $client.SendTimeout = 5000
        $stream = $client.GetStream()
        $reader = New-Object IO.StreamReader $stream
        $from = 0
        $agent = ''
        while ($line = $reader.ReadLine()) {
            if ($line -match '^Range: bytes=(\d+)-') { $from = [int]$Matches[1] }
            if ($line -match '^User-Agent: (.+)$') { $agent = $Matches[1] }
        }
        $left = $data.Length - $from
        if ($from -gt 0 -and $agent -eq 'gone') {
            $head = "HTTP/1.1 503 Service Unavailable`r`nContent-Length: 0`r`n"
            $send = 0
        } else {
            $head = "HTTP/1.1 206 Partial Content`r`nContent-Type: video/x-matroska`r`nAccept-Ranges: bytes`r`n" +
                "Content-Range: bytes $from-$($data.Length - 1)/$($data.Length)`r`nContent-Length: $left`r`n"
            $send = if ($from -eq 0 -and $agent -in 'breaks', 'gone') { [int]($data.Length * 0.4) } else { $left }
        }
        $bytes = [Text.Encoding]::ASCII.GetBytes("${head}Connection: close`r`n`r`n")
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Write($data, $from, $send)
    } catch [IO.IOException] {
        Write-Verbose 'The player closed the connection: it seeks, or has enough.'
    } finally {
        $client.Close()
    }
}
$listener.Stop()
