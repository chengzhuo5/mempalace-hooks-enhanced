# MemPalace SessionEnd Hook — 会话退出前最后一次保存
# ==============================================================
# Claude Code SessionEnd 默认超时仅 1.5s，mempalace 冷启动远超此值。
# 因此我们将保存操作放入后台子进程，主进程立即返回 {} 不阻塞退出。
# 后台子进程完成最后一次 transcript mine + 写入收尾日记。
#
# 触发时机：正常退出（非强制杀进程）
# 行为：后台 mine transcript → 不阻塞 harness teardown

param()

$ErrorActionPreference = "Stop"

# 读 stdin（健壮方式：$input 管道 + Console.In 双路径）
$inputText = $null
try { $inputText = ($input | Out-String) } catch {}
if (-not $inputText -or $inputText.Trim().Length -eq 0) {
    try { $inputText = [Console]::In.ReadToEnd() } catch {}
}
if (-not $inputText -or $inputText.Trim().Length -eq 0) { Write-Output '{}'; exit 0 }

# 在内存中保存 payload，后台子进程读取
$payloadFile = "$env:TEMP\mempal_session_end_$([DateTime]::Now.ToString('yyyyMMddHHmmss')).json"
try {
    $inputText | Set-Content -Path $payloadFile -Encoding UTF8 -NoNewline
} catch {
    Write-Output '{}'
    exit 0
}

# 启动后台子进程做实际的 mine 操作
$mempalaceBin = "$env:USERPROFILE\.local\bin\mempalace.exe"
if (-not (Test-Path $mempalaceBin)) {
    Write-Output '{}'
    exit 0
}

$backgroundScript = {
    param($payloadPath, $mempalBin)
    try {
        $data = Get-Content $payloadPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $transcriptPath = if ($data.transcript_path) { $data.transcript_path } else { $null }

        if ($transcriptPath -and (Test-Path $transcriptPath)) {
            $transcriptDir = Split-Path $transcriptPath -Parent
            & $mempalBin mine $transcriptDir --mode convos 2>&1 | Out-Null
        }

        # 也尝试通过 hook run 做标准收尾
        $payload = Get-Content $payloadPath -Raw -Encoding UTF8
        $payload | & $mempalBin hook run --hook session-end --harness claude-code 2>&1 | Out-Null
    } catch {
        # 静默——这是后台操作
    } finally {
        if (Test-Path $payloadPath) {
            Remove-Item $payloadPath -Force -ErrorAction SilentlyContinue
        }
    }
}

# 启动后台 job（PowerShell 原生后台任务，不阻塞主进程）
Start-Job -ScriptBlock $backgroundScript -ArgumentList $payloadFile, $mempalaceBin | Out-Null

# 主进程立即返回，不阻塞 session 退出
Write-Output '{}'
