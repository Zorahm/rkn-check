<#
.SYNOPSIS
  rkn_check.ps1 — проверка IP-блокировки, TLS/SNI и «заморозки» 16 КБ (ТСПУ) для Windows PowerShell.
.EXAMPLE
  .\rkn_check.ps1 1.2.3.4
  .\rkn_check.ps1 sync.example.com -Sni ya.ru
  .\rkn_check.ps1 sync.example.com --sni ya.ru
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Target,

    [Parameter()]
    [Alias('sni')]
    [string]$CustomSni,

    [Parameter()]
    [Alias('h')]
    [switch]$Help,

    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ExtraArgs
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'SilentlyContinue'

try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}

# Поддержка bash-стиля флагов (--sni, --help)
if ($ExtraArgs) {
    for ($idx = 0; $idx -lt $ExtraArgs.Count; $idx++) {
        $arg = $ExtraArgs[$idx]
        if ($arg -eq '--help' -or $arg -eq '-h') {
            $Help = $true
        } elseif ($arg -eq '--sni' -and ($idx + 1) -lt $ExtraArgs.Count) {
            $CustomSni = $ExtraArgs[$idx + 1]
            $idx++
        } elseif (-not $CustomSni -and $arg -notlike '-*') {
            $CustomSni = $arg
        }
    }
}

$IsTty = $true
try { $IsTty = -not [Console]::IsOutputRedirected } catch { $IsTty = $false }

$ESC = [char]27
if ($IsTty) {
    $BOLD   = "$ESC[1m"
    $DIM    = "$ESC[2m"
    $RED    = "$ESC[31m"
    $GREEN  = "$ESC[32m"
    $YELLOW = "$ESC[33m"
    $CYAN   = "$ESC[36m"
    $RESET  = "$ESC[0m"
} else {
    $BOLD = ''; $DIM = ''; $RED = ''; $GREEN = ''; $YELLOW = ''; $CYAN = ''; $RESET = ''
}

$SpinnerFrames = @('⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏')

function Format-Bytes {
    param([long]$Bytes)
    if ($Bytes -ge 1048576) { return ('{0:N2} MB' -f ($Bytes / 1048576)) }
    elseif ($Bytes -ge 1024) { return ('{0:N1} KB' -f ($Bytes / 1024)) }
    else { return "$Bytes B" }
}

function Write-BoxTop {
    param([string]$Title, [string]$Subtitle = '')
    $totalW = 70
    $left = "╭─ $Title "
    $right = if ($Subtitle) { " $Subtitle ─╮" } else { '╮' }
    $fill = $totalW - ($left.Length + $right.Length)
    if ($fill -lt 1) { $fill = 1 }
    $line = '─' * $fill
    Write-Host "${DIM}╭─${RESET} ${BOLD}${CYAN}$Title${RESET} ${DIM}$line$right${RESET}"
}

function Write-BoxBottom {
    $line = '─' * 70
    Write-Host "${DIM}╰$line╯${RESET}"
}

function Write-Section {
    param([string]$Title)
    $line = '─' * 70
    Write-Host "  ${BOLD}$Title${RESET}"
    Write-Host "  ${DIM}$line${RESET}"
}

function Invoke-WithSpinner {
    param(
        [string]$Label,
        [scriptblock]$ScriptBlock,
        [object[]]$ArgumentList = @()
    )

    $ps = [PowerShell]::Create()
    $null = $ps.AddScript($ScriptBlock)
    foreach ($a in $ArgumentList) { $null = $ps.AddArgument($a) }
    $async = $ps.BeginInvoke()

    $i = 0
    if ($IsTty) {
        try { [Console]::CursorVisible = $false } catch {}
        while (-not $async.IsCompleted) {
            $frame = $SpinnerFrames[$i % $SpinnerFrames.Count]
            Write-Host -NoNewline "`r  ${CYAN}$frame${RESET} $Label"
            $i++
            Start-Sleep -Milliseconds 80
        }
        Write-Host -NoNewline "`r$ESC[K"
        try { [Console]::CursorVisible = $true } catch {}
    } else {
        $async.AsyncWaitHandle.WaitOne() | Out-Null
    }

    try {
        $result = $ps.EndInvoke($async)
        return $result
    } finally {
        $ps.Dispose()
    }
}

function Show-Usage {
    Write-Host ''
    Write-BoxTop 'rkn_check.ps1' 'Проверка доступности и ТСПУ'
    Write-Host "${DIM}│${RESET}  Проверка IP-блокировки, TLS/SNI и «заморозки» 16 КБ (ТСПУ)"
    Write-BoxBottom
    Write-Host ''
    Write-Host "  ${BOLD}Использование:${RESET}"
    Write-Host "    ${CYAN}.\rkn_check.ps1 <цель> [-Sni <домен>]${RESET}"
    Write-Host "        ${DIM}Проверить цель с Windows (IP, IP:порт, домен или URL).${RESET}"
    Write-Host ''
    Write-Host "  ${BOLD}Примеры:${RESET}"
    Write-Host '    .\rkn_check.ps1 1.2.3.4'
    Write-Host '    .\rkn_check.ps1 1.2.3.4:8080'
    Write-Host '    .\rkn_check.ps1 sync.example.com -Sni ya.ru'
    Write-Host ''
    Write-Host "  ${DIM}Чтобы поднять маяк на VPS (Linux), используй: ./rkn_check.sh server${RESET}"
    Write-Host ''
}

if ($Help -or -not $Target -or $Target -eq '-h' -or $Target -eq '--help') {
    Show-Usage
    exit 0
}

# --- Универсальный TCP/TLS/HTTP-зонд на .NET ---
$ProbeScript = {
    param(
        [string]$ConnectHost,
        [int]$Port,
        [string]$Scheme,
        [string]$HostHeader,
        [string]$SniHost,
        [string]$PathAndQuery,
        [string]$Method,
        [string]$RangeHeader,
        [int]$ConnectTimeoutMs,
        [int]$TotalTimeoutMs
    )

    $swTotal = [System.Diagnostics.Stopwatch]::StartNew()
    $swConn  = [System.Diagnostics.Stopwatch]::new()
    $swTls   = [System.Diagnostics.Stopwatch]::new()

    $tcpOk = $false
    $tlsOk = ($Scheme -ne 'https')
    $httpCode = 0
    $bytesRead = [long]0
    $timedOut = $false
    $errMsg = ''
    $tConn = 0.0
    $tTls = 0.0

    $client = [System.Net.Sockets.TcpClient]::new()
    $stream = $null

    try {
        $swConn.Start()
        $connTask = $client.ConnectAsync($ConnectHost, $Port)
        if (-not $connTask.Wait($ConnectTimeoutMs)) {
            $timedOut = $true
            throw [System.TimeoutException]::new('TCP connect timeout')
        }
        if ($connTask.IsFaulted) {
            throw $connTask.Exception.InnerException
        }
        $swConn.Stop()
        $tConn = [Math]::Round($swConn.Elapsed.TotalSeconds, 3)
        $tcpOk = $true

        $netStream = $client.GetStream()

        if ($Scheme -eq 'https') {
            $swTls.Start()
            $cb = [System.Net.Security.RemoteCertificateValidationCallback]{ $true }
            $ssl = [System.Net.Security.SslStream]::new($netStream, $false, $cb)
            $remMs = [Math]::Max(500, $TotalTimeoutMs - [int]$swTotal.ElapsedMilliseconds)
            $ssl.ReadTimeout = $remMs
            $ssl.WriteTimeout = $remMs
            $authTask = $ssl.AuthenticateAsClientAsync($SniHost)
            if (-not $authTask.Wait($remMs)) {
                $timedOut = $true
                throw [System.TimeoutException]::new('TLS handshake timeout')
            }
            if ($authTask.IsFaulted) {
                throw $authTask.Exception.InnerException
            }
            $swTls.Stop()
            $tTls = [Math]::Round($swTls.Elapsed.TotalSeconds, 3)
            $tlsOk = $true
            $stream = $ssl
        } else {
            $stream = $netStream
        }

        $reqLines = @(
            "$Method $PathAndQuery HTTP/1.1",
            "Host: $HostHeader",
            'User-Agent: rkn_check/1.0',
            'Accept: */*',
            'Connection: close'
        )
        if ($RangeHeader) {
            $reqLines += "Range: $RangeHeader"
        }
        $reqText = ($reqLines -join "`r`n") + "`r`n`r`n"
        $reqBytes = [System.Text.Encoding]::ASCII.GetBytes($reqText)

        $remMs = [Math]::Max(200, $TotalTimeoutMs - [int]$swTotal.ElapsedMilliseconds)
        $stream.WriteTimeout = $remMs
        $stream.Write($reqBytes, 0, $reqBytes.Length)
        $stream.Flush()

        $buf = New-Object byte[] 16384
        $headerDone = $false
        $headerBuf = [System.Collections.Generic.List[byte]]::new()

        while ($true) {
            $remMs = $TotalTimeoutMs - [int]$swTotal.ElapsedMilliseconds
            if ($remMs -le 0) {
                $timedOut = $true
                break
            }
            $stream.ReadTimeout = $remMs
            $readTask = $stream.ReadAsync($buf, 0, $buf.Length)
            if (-not $readTask.Wait($remMs)) {
                $timedOut = $true
                break
            }
            if ($readTask.IsFaulted) {
                throw $readTask.Exception.InnerException
            }
            $n = $readTask.Result
            if ($n -le 0) { break }

            if (-not $headerDone) {
                for ($k = 0; $k -lt $n; $k++) {
                    $headerBuf.Add($buf[$k])
                    $cnt = $headerBuf.Count
                    if ($cnt -ge 4 -and
                        $headerBuf[$cnt - 4] -eq 13 -and
                        $headerBuf[$cnt - 3] -eq 10 -and
                        $headerBuf[$cnt - 2] -eq 13 -and
                        $headerBuf[$cnt - 1] -eq 10) {
                        $headerDone = $true
                        $hdrText = [System.Text.Encoding]::ASCII.GetString($headerBuf.ToArray())
                        if ($hdrText -match '^HTTP/\d+\.\d+\s+(\d{3})') {
                            $httpCode = [int]$Matches[1]
                        }
                        $bodyChunk = $n - ($k + 1)
                        if ($bodyChunk -gt 0) {
                            $bytesRead += $bodyChunk
                        }
                        break
                    }
                }
            } else {
                $bytesRead += $n
            }
        }
    } catch {
        $errMsg = $_.Exception.Message
        if ($_.Exception -is [System.TimeoutException]) {
            $timedOut = $true
        }
    } finally {
        if ($stream) { try { $stream.Dispose() } catch {} }
        if ($client) { try { $client.Dispose() } catch {} }
    }

    [PSCustomObject]@{
        TcpOk     = $tcpOk
        TlsOk     = $tlsOk
        HttpCode  = $httpCode
        Bytes     = $bytesRead
        TimedOut  = $timedOut
        TConn     = $tConn
        TTls      = $tTls
        Error     = $errMsg
    }
}

# --- Умный разбор цели ---
if ($Target -match '^https?://') {
    $Url = $Target
} elseif ($Target -match ':') {
    $restPart = $Target.Substring($Target.IndexOf(':') + 1)
    if ($restPart -match '/') {
        $Url = "http://$Target"
    } elseif ($restPart -eq '443') {
        $Url = "https://$Target/"
    } else {
        $Url = "http://$Target/big.bin"
    }
} elseif ($Target -match '^\d{1,3}(\.\d{1,3}){3}$') {
    $beaconProbe = Invoke-WithSpinner -Label "Ищу маяк на ${Target}:8080..." -ScriptBlock $ProbeScript -ArgumentList @(
        $Target, 8080, 'http', "${Target}:8080", $Target, '/big.bin', 'HEAD', '', 2000, 3000
    )
    if ($beaconProbe.HttpCode -eq 200) {
        $Url = "http://${Target}:8080/big.bin"
    } else {
        $Url = "https://${Target}/"
    }
} else {
    $Url = "https://${Target}/"
}

$uri = [System.Uri]$Url
$Scheme = $uri.Scheme
$HostName = $uri.Host
$Port = if ($uri.IsDefaultPort) { if ($Scheme -eq 'https') { 443 } else { 80 } } else { $uri.Port }
$PathAndQuery = if ($uri.PathAndQuery) { $uri.PathAndQuery } else { '/' }

# --- Определение IP и AS ---
$IP = ''
if ($HostName -match '^\d{1,3}(\.\d{1,3}){3}$') {
    $IP = $HostName
} else {
    try {
        $addrs = [System.Net.Dns]::GetHostAddresses($HostName) | Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork }
        if ($addrs) { $IP = $addrs[0].IPAddressToString }
    } catch {}
}

$AsnInfo = ''
if ($IP) {
    $AsnInfo = Invoke-WithSpinner -Label "Определяю AS для $IP..." -ScriptBlock {
        param($TargetIp)
        try {
            $c = [System.Net.Sockets.TcpClient]::new()
            $t = $c.ConnectAsync('whois.cymru.com', 43)
            if ($t.Wait(3000) -and -not $t.IsFaulted) {
                $s = $c.GetStream()
                $s.ReadTimeout = 3000
                $s.WriteTimeout = 3000
                $q = [System.Text.Encoding]::ASCII.GetBytes(" -v $TargetIp`r`n")
                $s.Write($q, 0, $q.Length)
                $s.Flush()
                $sr = [System.IO.StreamReader]::new($s, [System.Text.Encoding]::ASCII)
                $resp = $sr.ReadToEnd()
                $c.Dispose()
                $lines = $resp -split "`r?`n" | Where-Object { $_.Trim() -ne '' }
                if ($lines.Count -gt 0) {
                    return $lines[-1].Trim()
                }
            }
            $c.Dispose()
        } catch {}
        return ''
    } -ArgumentList @($IP)
}

Write-Host ''
Write-BoxTop 'rkn_check.ps1' 'Проверка доступности и ТСПУ'
Write-Host ("${DIM}│${RESET}  ${BOLD}{0,-6}${RESET} ${CYAN}{1}${RESET}" -f 'Цель', $Url)
if ($CustomSni) { Write-Host ("${DIM}│${RESET}  ${BOLD}{0,-6}${RESET} {1}" -f 'SNI', $CustomSni) }
if ($IP)        { Write-Host ("${DIM}│${RESET}  ${BOLD}{0,-6}${RESET} {1}" -f 'IP', $IP) }
if ($AsnInfo)   { Write-Host ("${DIM}│${RESET}  ${BOLD}{0,-6}${RESET} ${DIM}{1}${RESET}" -f 'AS', $AsnInfo) }
Write-BoxBottom
Write-Host ''

$ConnectHost = if ($IP) { $IP } else { $HostName }
$SniTarget   = if ($CustomSni) { $CustomSni } else { $HostName }
$HostHeader  = if ($CustomSni) { $CustomSni } else { $HostName }

$tcpOkCount = 0
$tlsOkCount = 0
$freezeHits = 0
$okHits     = 0
$maxBytes   = [long]0

Write-Section 'Тест 1/2 · Скачивание (3 прогона, таймаут 12с)'
for ($i = 1; $i -le 3; $i++) {
    $res = Invoke-WithSpinner -Label "Прогон $i из 3..." -ScriptBlock $ProbeScript -ArgumentList @(
        $ConnectHost, $Port, $Scheme, $HostHeader, $SniTarget, $PathAndQuery, 'GET', '', 5000, 12000
    )

    if ($res.TcpOk) { $tcpOkCount++ }
    if ($res.TlsOk) { $tlsOkCount++ }
    if ($res.Bytes -gt $maxBytes) { $maxBytes = $res.Bytes }

    if ($res.TimedOut -and $res.Bytes -ge 1024 -and $res.Bytes -le 65536) {
        $freezeHits++
        $kb = [Math]::Floor($res.Bytes / 1024)
        $statusPlain = "⚠ FREEZE ~$kb KB"
        $statusColor = $YELLOW
    } elseif (-not $res.TimedOut -and $res.TcpOk -and $res.TlsOk -and $res.HttpCode -gt 0) {
        $okHits++
        $statusPlain = '✔ OK'
        $statusColor = $GREEN
    } else {
        $reason = if ($res.TimedOut) { 'timeout' } else { 'error' }
        $statusPlain = "✖ FAIL ($reason)"
        $statusColor = $RED
    }

    $paddedStatus = $statusPlain.PadRight(18)
    $humanBytes = (Format-Bytes $res.Bytes).PadRight(9)
    $codeStr = ('{0:000}' -f $res.HttpCode)
    $tConnStr = ('{0:0.000}' -f $res.TConn)
    $tTlsStr  = ('{0:0.000}' -f $res.TTls)

    if ($Scheme -eq 'https') {
        Write-Host ("  ${DIM}#$i${RESET}  ${statusColor}$paddedStatus${RESET}  ${DIM}HTTP${RESET} $codeStr  $humanBytes  ${DIM}tcp${RESET} ${tConnStr}s  ${DIM}tls${RESET} ${tTlsStr}s")
    } else {
        Write-Host ("  ${DIM}#$i${RESET}  ${statusColor}$paddedStatus${RESET}  ${DIM}HTTP${RESET} $codeStr  $humanBytes  ${DIM}tcp${RESET} ${tConnStr}s")
    }
}

Write-Host ''
Write-Section 'Тест 2/2 · Короткие запросы (Range: 0-2047)'
$shortOk = 0
$dots = ''
for ($i = 1; $i -le 3; $i++) {
    $res = Invoke-WithSpinner -Label "Короткий запрос $i из 3..." -ScriptBlock $ProbeScript -ArgumentList @(
        $ConnectHost, $Port, $Scheme, $HostHeader, $SniTarget, $PathAndQuery, 'GET', 'bytes=0-2047', 4000, 5000
    )
    if ($res.TcpOk -and $res.TlsOk -and $res.HttpCode -gt 0 -and -not $res.TimedOut) {
        $shortOk++
        $dots += "${GREEN}●${RESET} "
    } else {
        $dots += "${RED}○${RESET} "
    }
}
Write-Host "  Прошло:  $dots ${BOLD}($shortOk / 3)${RESET}"

Write-Host ''
Write-BoxTop 'Вердикт'
if ($tcpOkCount -eq 0) {
    Write-Host "${DIM}│${RESET}  ${RED}${BOLD}[IP / PORT BLOCK]${RESET}"
    Write-Host "${DIM}│${RESET}  TCP-рукопожатие не проходит. Вероятна блокировка IP/порта или закрыт порт."
} elseif ($Scheme -eq 'https' -and $tlsOkCount -eq 0) {
    Write-Host "${DIM}│${RESET}  ${RED}${BOLD}[TLS / SNI BLOCK]${RESET}"
    Write-Host "${DIM}│${RESET}  TCP открывается, но соединение рвётся/виснет на TLS-рукопожатии (блок SNI/DPI)."
} elseif ($freezeHits -ge 2) {
    Write-Host "${DIM}│${RESET}  ${YELLOW}${BOLD}[TCP FREEZE 16 KB]${RESET}"
    Write-Host "${DIM}│${RESET}  Соединение открывается, но стабильно встаёт на ~4–40 КБ."
    Write-Host "${DIM}│${RESET}  Похоже на заморозку AS/подсети со стороны ТСПУ."
} elseif ($okHits -ge 2) {
    if ($maxBytes -lt 65536) {
        Write-Host "${DIM}│${RESET}  ${YELLOW}${BOLD}[МАЛО ДАННЫХ]${RESET}"
        Write-Host "${DIM}│${RESET}  Ответ меньше 64 КБ ($(Format-Bytes $maxBytes)) — заморозку 16 КБ не поймать."
        Write-Host "${DIM}│${RESET}  ${DIM}Подсказка: запусти './rkn_check.sh server' на проверяемом VPS и повтори тест.${RESET}"
    } else {
        Write-Host "${DIM}│${RESET}  ${GREEN}${BOLD}[OK]${RESET}"
        Write-Host "${DIM}│${RESET}  Скачалось целиком ($(Format-Bytes $maxBytes)). Блокировки IP и заморозки 16 КБ нет."
    }
} else {
    Write-Host "${DIM}│${RESET}  ${YELLOW}${BOLD}[НЕОДНОЗНАЧНО]${RESET}"
    Write-Host "${DIM}│${RESET}  Есть обрывы без чёткого паттерна 16 КБ. Повтори с другого провайдера."
}
Write-BoxBottom
Write-Host ''
