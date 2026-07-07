# MemPalace PreCompact Hook — 压缩前紧急保存 + 快速备份
# ==============================================================
# 上下文窗口满时触发。在 AI 丢失上下文之前：
#   1. 自动 mine transcript → palace（捕获原始 tool output）
#   2. 快速备份 ChromaDB 状态（防止压缩后数据异常）
#   3. 阻塞 AI 保存所有关键信息
#
# Claude Code 发送到 stdin 的 JSON：
#   session_id, transcript_path, cwd

$ErrorActionPreference = "Stop"

# 读 stdin（健壮方式：$input 管道 + Console.In 双路径）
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
    Write-Output '{}'
    exit 0
}

$sessionId = if ($hookData.session_id) { $hookData.session_id } else { "unknown" }
$transcriptPath = if ($hookData.transcript_path) {
    $hookData.transcript_path -replace '^~', $env:USERPROFILE
} else { $null }

$mempBin = "$env:USERPROFILE\.local\bin\mempalace.exe"

# === 1. 快速备份 ChromaDB 状态 ===
$backupDir = "$env:USERPROFILE\.mempalace\backups\precompact"
if (-not (Test-Path $backupDir)) {
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
}

$chromaDataPath = "$env:USERPROFILE\.mempalace\chroma_data"
if (Test-Path $chromaDataPath) {
    $backupName = "precompact_$(Get-Date -Format 'yyyyMMdd_HHmmss').zip"
    try {
        Compress-Archive -Path $chromaDataPath -DestinationPath "$backupDir\$backupName" `
            -CompressionLevel Fastest -Force -ErrorAction SilentlyContinue
    } catch {
        # 备份失败不阻塞 compaction
    }

    # 只保留最近 10 个 precompact 备份
    try {
        Get-ChildItem $backupDir -Filter "precompact_*.zip" -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            Select-Object -Skip 10 |
            Remove-Item -Force -ErrorAction SilentlyContinue
    } catch {}
}

# === 2. 自动 mine transcript（后台 job，不阻塞 compaction） ===
if ($transcriptPath -and (Test-Path $transcriptPath) -and (Test-Path $mempBin)) {
    if ($transcriptPath -match '\.json[l]?$' -and $transcriptPath -notmatch '\.\./|\.\.\\') {
        $td = Split-Path $transcriptPath -Parent
        Start-Job -Name "mempal_precompact_mine" -ArgumentList $mempBin, $td -ScriptBlock {
            param($bin, $dir)
            & $bin mine $dir --mode convos 2>&1 | Out-Null
        } | Out-Null
    }
}

# === 3. 调 mempalace hook run 做标准 precompact 流程 ===
if (Test-Path $mempBin) {
    try {
        $hookOutput = $inputText | & $mempBin hook run --hook precompact --harness claude-code 2>&1 | Out-String
        Write-Output $hookOutput
    } catch {
        Write-Output '{}'
    }
} else {
    Write-Output '{}'
}
