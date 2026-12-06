# 启动答疑桥 + Docker 端口转发（v1.28.0）
#
# 为什么要 Docker 那一层：Windows 防火墙默认拦入站，而加规则需要管理员。
# Docker Desktop 发布的端口自带放行规则，所以用一个容器做 TCP 转发：
#   手机 -> 192.168.10.18:8771 -> 容器 -> 宿主机 127.0.0.1:8770 -> 桥
#
# 用法：powershell -ExecutionPolicy Bypass -File tool\learn_bridge_start.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

# 1) 桥本体（已在跑就跳过）
$running = Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object { $_.CommandLine -like '*learn_bridge.js*' }
if (-not $running) {
    $bridge = Join-Path $root 'tool\learn_bridge.js'
    Start-Process -FilePath 'node' -ArgumentList $bridge -WorkingDirectory $root -WindowStyle Hidden
    Write-Host 'bridge started (8770)'
    Start-Sleep -Seconds 2
} else {
    Write-Host ("bridge already running (PID " + $running.ProcessId + ")")
}

# 2) Docker 转发容器
$exists = docker ps -a --filter name=learn-proxy --format '{{.Names}}'
if ($exists -eq 'learn-proxy') {
    $up = docker ps --filter name=learn-proxy --format '{{.Status}}'
    if (-not $up) { docker start learn-proxy | Out-Null }
    Write-Host 'proxy container present'
} else {
    $fwd = "require('net').createServer(function(c){var s=require('net').connect(8770,'host.docker.internal');c.pipe(s);s.pipe(c);s.on('error',function(){c.destroy()});c.on('error',function(){s.destroy()})}).listen(8770,'0.0.0.0')"
    docker run -d --name learn-proxy -p 8771:8770 --add-host=host.docker.internal:host-gateway --entrypoint node ghcr.io/bookorbit/bookorbit:3.9.0 -e $fwd | Out-Null
    Write-Host 'proxy container created'
}

# 3) 报地址
Start-Sleep -Seconds 3
$ip = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.InterfaceAlias -match 'WLAN|Wi-Fi' -and $_.IPAddress -notmatch '^169' } | Select-Object -First 1).IPAddress
Write-Host ''
Write-Host ("phone bridge url: http://" + $ip + ":8771")
try {
    $h = Invoke-RestMethod ("http://127.0.0.1:8771/learn/health") -TimeoutSec 5
    Write-Host ("health: skill=" + $h.skillBytes + " chars, key=" + $h.hasKey)
} catch {
    Write-Host ("health check failed: " + $_)
}
