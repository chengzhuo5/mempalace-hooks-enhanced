# MemPalace Stop Hook v2 — 每 15 轮对话自动保存
# ==============================================================
# 替代简化版 mempal_stop_hook.ps1，完整实现原版 shell hook 逻辑：
#   1. 每 15 条人类消息触发一次保存
#   2. 自动 mine transcript（捕获原始 tool output）
#   3. 可选阻塞 AI 写日记（MEMPAL_VERBOSE=true 时）
#   4. stop_hook_active 守卫防止无限循环
#
# Claude Code 发送到 stdin 的 JSON：
#   session_id       — 唯一会话标识
#   stop_hook_active — true 时表示已在保存循环中，直接放行
#   transcript_path  — JSONL transcript 文件路径
#   cwd              — 当前工作目录

param()

$ErrorActionPreference = "Stop"
$script:stateDir = "$env:USERPROFILE\.mempalace\hook_state"
$script:saveInterval = 15

# 确保状态目录存在
if (-not (Test-Path $script:stateDir)) {
    New-Item -ItemType Directory -Path $script:stateDir -Force | Out-Null
}

# === 读取 stdin（健壮方式：$input 管道 + Console.In 双路径） ===
$inputText = $null
try { $inputText = ($input | Out-String) } catch {}
if (-not $inputText -or $inputText.Trim().Length -eq 0) {
    try { $inputText = [Console]::In.ReadToEnd() } catch {}
}
if (-not $inputText -or $inputText.Trim().Length -eq 0) { Write-Output '{}'; exit 0 }

# === 解析 JSON ===
try {
    $hookData = $inputText | ConvertFrom-Json
} catch {
    Add-Content "$script:stateDir\hook.log" -Value "[$(Get-Date -Format 'HH:mm:ss')] WARN: JSON parse failed"
    Write-Output '{}'
    exit 0
}

$sessionId = if ($hookData.session_id) { $hookData.session_id } else { "unknown" }
$stopHookActive = if ($hookData.stop_hook_active) {
    $hookData.stop_hook_active -eq $true -or $hookData.stop_hook_active -eq "True" -or $hookData.stop_hook_active -eq "true"
} else { $false }
$transcriptPath = if ($hookData.transcript_path) {
    $hookData.transcript_path -replace '^~', $env:USERPROFILE
} else { $null }

# === 如果在保存循环中，直接放行（防止无限循环） ===
if ($stopHookActive) {
    Write-Output '{}'
    exit 0
}

# === 统计人类消息数 ===
$exchangeCount = 0
if ($transcriptPath -and (Test-Path $transcriptPath)) {
    try {
        $lines = Get-Content $transcriptPath -Encoding UTF8 -ErrorAction Stop
        $userMessages = foreach ($line in $lines) {
            try {
                $entry = $line | ConvertFrom-Json
                $msg = $entry.message
                if ($msg -and $msg.role -eq "user") {
                    $content = if ($msg.content) { $msg.content } else { "" }
                    if ($content -is [string] -and $content -notmatch '<command-message>') {
                        $line
                    }
                }
            } catch {
                # 跳过无法解析的行
            }
        }
        $exchangeCount = @($userMessages).Count
    } catch {
        $exchangeCount = 0
    }
} else {
    if ($transcriptPath) {
        Add-Content "$script:stateDir\hook.log" -Value "[$(Get-Date -Format 'HH:mm:ss')] WARN: transcript not found: $transcriptPath"
    }
    $exchangeCount = 0
}

# === 检查距上次保存的轮数 ===
$lastSaveFile = "$script:stateDir\$($sessionId -replace '[^\w\-]', '_')_last_save"
$lastSave = 0
if (Test-Path $lastSaveFile) {
    try {
        $raw = Get-Content $lastSaveFile -Raw -ErrorAction Stop
        if ($raw -match '^\d+$') { $lastSave = [int]$raw }
    } catch {}
}

$sinceLast = $exchangeCount - $lastSave

# 记录 debug 日志
Add-Content "$script:stateDir\hook.log" -Value "[$(Get-Date -Format 'HH:mm:ss')] Session $sessionId : $exchangeCount exchanges, $sinceLast since last save"

# === 决定是否触发保存 ===
if ($sinceLast -ge $script:saveInterval -and $exchangeCount -gt 0) {
    # 更新保存标记
    $exchangeCount | Set-Content $lastSaveFile -NoNewline

    Add-Content "$script:stateDir\hook.log" -Value "[$(Get-Date -Format 'HH:mm:ss')] TRIGGERING SAVE at exchange $exchangeCount"

    # === 后台 mine transcript（捕获原始 tool output） ===
    $mempalaceBin = "$env:USERPROFILE\.local\bin\mempalace.exe"
    if (Test-Path $mempalaceBin) {
        # 1. Mine transcript（后台 job，不阻塞 hook 返回）
        if ($transcriptPath -and (Test-Path $transcriptPath) -and $transcriptPath -match '\.json[l]?$') {
            if ($transcriptPath -notmatch '\.\./|\.\.\\') {
                $td = Split-Path $transcriptPath -Parent
                Start-Job -Name "mempal_mine_transcript" -ArgumentList $mempalaceBin, $td -ScriptBlock {
                    param($bin, $dir)
                    & $bin mine $dir --mode convos 2>&1 | Out-Null
                } | Out-Null
            }
        }

        # 2. 额外 mine 项目文件（如果设置了 MEMPAL_DIR 环境变量）
        $mempalDir = $env:MEMPAL_DIR
        if ($mempalDir -and (Test-Path $mempalDir)) {
            Start-Job -Name "mempal_mine_project" -ArgumentList $mempalaceBin, $mempalDir -ScriptBlock {
                param($bin, $dir)
                & $bin mine $dir --mode projects 2>&1 | Out-Null
            } | Out-Null
        }
    }

    # === 决定是否阻塞 AI ===
    $verboseMode = $env:MEMPAL_VERBOSE -eq "true" -or $env:MEMPAL_VERBOSE -eq "1"
    if ($verboseMode) {
        # 阻塞模式：让 AI 写日记
        Write-Output '{"decision":"block","reason":"MemPalace save checkpoint. Write a brief session diary entry covering key topics, decisions, and code changes since the last save. Use verbatim quotes where possible. Continue after saving."}'
    } else {
        # 静默模式：不阻塞
        Write-Output '{}'
    }
} else {
    # 还没到保存时机
    Write-Output '{}'
}
