# MemPalace 日常维护脚本
# ==============================================================
# 建议通过 Windows Task Scheduler 每天凌晨运行一次。
# 手动运行：pwsh -File mempal_maintenance.ps1 [-SkipBackup]
#
# 功能：
#   1. 健康检查 — ChromaDB 连接性 + palace 路径 + 基本计数
#   2. 状态快照 — 记录 drawer/wing/room 分布，对比上次变化
#   3. 审计变化 — 新增/删除的 drawer 数量变化
#   4. 旧内容扫描 — 列出 90 天以上未更新的 wing，生成审查报告
#   5. ChromaDB 备份 — zip 数据目录到 backups/

param(
    [switch]$SkipBackup,
    [switch]$Verbose
)

$ErrorActionPreference = "Continue"
$script:maintenanceDir = "$env:USERPROFILE\.mempalace\maintenance"
$script:backupDir = "$env:USERPROFILE\.mempalace\backups"
$script:logFile = "$script:maintenanceDir\maintenance.log"
$script:snapshotFile = "$script:maintenanceDir\latest_snapshot.json"
$script:staleDays = 90

# 确保目录存在
@($script:maintenanceDir, $script:backupDir) | ForEach-Object {
    if (-not (Test-Path $_)) {
        New-Item -ItemType Directory -Path $_ -Force | Out-Null
    }
}

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] [$Level] $Message"
    Add-Content $script:logFile -Value $line
    if ($Verbose) { Write-Host $line }
}

function Get-MempalaceBin {
    $candidates = @(
        "$env:USERPROFILE\.local\bin\mempalace.exe",
        "$env:USERPROFILE\AppData\Roaming\uv\tools\mempalace\Scripts\mempalace.exe"
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { return $c }
    }
    return $null
}

function Get-PalacePath {
    # Try env var first, then default
    $envPath = $env:MEMPALACE_PALACE_PATH
    if (-not $envPath) { $envPath = $env:MEMPAL_PALACE_PATH }
    if ($envPath -and (Test-Path $envPath)) { return $envPath }

    # Default ChromaDB location for mempalace
    $defaultPath = "$env:USERPROFILE\.mempalace\chroma_data"
    if (Test-Path $defaultPath) { return $defaultPath }

    # Check config.json
    $configPath = "$env:USERPROFILE\.mempalace\config.json"
    if (Test-Path $configPath) {
        try {
            $cfg = Get-Content $configPath -Raw | ConvertFrom-Json
            $cfgPalace = $cfg.palace_path
            if ($cfgPalace -and (Test-Path $cfgPalace)) { return $cfgPalace }
        } catch {}
    }

    return $defaultPath
}

# ============================================================
# 1. 健康检查
# ============================================================
Write-Log "========== MemPalace Maintenance Start =========="

$mempBin = Get-MempalaceBin
if (-not $mempBin) {
    Write-Log "CRITICAL: mempalace CLI not found" "ERROR"
    exit 1
}
Write-Log "mempalace binary: $mempBin"

$palacePath = Get-PalacePath
Write-Log "Palace path: $palacePath"

# 检查 ChromaDB 数据目录
$chromaDir = $palacePath
if (-not (Test-Path $chromaDir)) {
    Write-Log "CRITICAL: ChromaDB directory not found at $chromaDir" "ERROR"
    exit 1
}

# 检查目录大小
try {
    $dirSize = (Get-ChildItem $chromaDir -Recurse -File -ErrorAction Stop | Measure-Object -Property Length -Sum).Sum
    $dirSizeMB = [math]::Round($dirSize / 1MB, 1)
    Write-Log "ChromaDB directory size: ${dirSizeMB}MB"
} catch {
    Write-Log "WARN: Could not measure ChromaDB directory size: $_" "WARN"
}

# 健康检查：调用 mempalace status
try {
    $statusOutput = & $mempBin status 2>&1 | Out-String
    Write-Log "Status output (first 500 chars): $($statusOutput.Substring(0, [Math]::Min(500, $statusOutput.Length)))"

    $healthy = $statusOutput -match "drawers|wing|palace" -and $LASTEXITCODE -eq 0
    if (-not $healthy) {
        Write-Log "WARN: status command returned unexpected output" "WARN"
    }
} catch {
    Write-Log "WARN: status check failed: $_" "WARN"
}

# ============================================================
# 2. 状态快照 + 审计变化
# ============================================================
Write-Log "--- Snapshot ---"

# 读取上次快照（用于对比）
$previousSnapshot = $null
if (Test-Path $script:snapshotFile) {
    try {
        $previousSnapshot = Get-Content $script:snapshotFile -Raw | ConvertFrom-Json
    } catch {
        Write-Log "WARN: Could not parse previous snapshot" "WARN"
    }
}

# 创建新快照
$currentSnapshot = @{
    timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    palace_path = $palacePath
}

# 获取状态（mempalace status 输出包含 drawer/wing 计数）
try {
    $statusOutput = & $mempBin status 2>&1 | Out-String
    # 解析 drawer 数："MemPalace Status — 28675 drawers"
    if ($statusOutput -match '(\d[\d,]*)\s*drawers?') {
        $currentSnapshot.drawer_count = [int]($Matches[1] -replace ',', '')
    } else {
        $currentSnapshot.drawer_count = "unknown"
    }

    # 统计 wing 数：查找 "WING:" 前缀行
    $wingMatches = [regex]::Matches($statusOutput, 'WING:\s+(\S+)')
    $wings = $wingMatches | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique
    $currentSnapshot.wing_count = @($wings).Count

    $currentSnapshot.status_raw = ($statusOutput -split "`n" | Select-Object -First 30) -join "`n"
} catch {
    Write-Log "WARN: Could not parse status: $_" "WARN"
    $currentSnapshot.drawer_count = "unknown"
    $currentSnapshot.wing_count = "unknown"
}

# 获取磁盘空间
try {
    $drive = Get-PSDrive -Name (Split-Path $chromaDir -Qualifier).TrimEnd(':')
    if ($drive) {
        $currentSnapshot.disk_free_gb = [math]::Round($drive.Free / 1GB, 1)
    }
} catch {}

# 保存快照
$currentSnapshot | ConvertTo-Json -Depth 3 | Set-Content $script:snapshotFile -Encoding UTF8
Write-Log "Snapshot saved: drawers=$($currentSnapshot.drawer_count)"

# 审计变化
if ($previousSnapshot -and $previousSnapshot.drawer_count -ne "unknown" -and $currentSnapshot.drawer_count -ne "unknown") {
    try {
        $prevCount = [int]$previousSnapshot.drawer_count
        $currCount = [int]$currentSnapshot.drawer_count
        $delta = $currCount - $prevCount
        if ($delta -ne 0) {
            $direction = if ($delta -gt 0) { "+" } else { "" }
            Write-Log "AUDIT: Drawer count changed: $prevCount -> $currCount ($direction$delta)"
            # 记录变化到审计文件
            $auditEntry = @{
                timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
                previous_count = $prevCount
                current_count = $currCount
                delta = $delta
            }
            $auditEntry | ConvertTo-Json -Compress | Add-Content "$script:maintenanceDir\audit_trail.jsonl"
        }
    } catch {}
}

# ============================================================
# 3. 旧内容扫描
# ============================================================
Write-Log "--- Stale content scan ---"

# 查找 90 天前修改的 ChromaDB 文件（作为 proxy——drawer 本身没有 file timestamp）
# 更好的方式：通过 mempalace list-drawers 按 wing 列出，检查最近活动
# 这里用文件系统时间作为近似
try {
    $staleDate = (Get-Date).AddDays(-$script:staleDays)
    $oldFiles = Get-ChildItem $chromaDir -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $staleDate } |
        Sort-Object LastWriteTime |
        Select-Object -First 100

    $oldFileCount = @($oldFiles).Count
    Write-Log "Files older than $script:staleDays days: $oldFileCount"

    if ($oldFileCount -gt 0) {
        $oldestFile = $oldFiles | Select-Object -First 1
        Write-Log "Oldest file: $($oldestFile.Name) ($($oldestFile.LastWriteTime.ToString('yyyy-MM-dd')))"
    }

    # 生成审查报告
    $staleReport = @"
MemPalace Stale Content Report
Generated: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
Stale threshold: $script:staleDays days
Total files older than threshold: $oldFileCount

Oldest 10 files:
$($oldFiles | Select-Object -First 10 | ForEach-Object { "$($_.LastWriteTime.ToString('yyyy-MM-dd')) $($_.FullName.Replace($chromaDir, ''))" } | Out-String)

Recommendation: Run `mempalace sync --apply` to clean up orphaned drawers.
To review specific old content, use `mempalace search <query> --wing <wing>`.
"@
    $staleReport | Set-Content "$script:maintenanceDir\stale_report_$(Get-Date -Format 'yyyyMMdd').txt" -Encoding UTF8
    Write-Log "Stale report saved to maintenance dir"
} catch {
    Write-Log "WARN: Stale scan failed: $_" "WARN"
}

# ============================================================
# 4. ChromaDB 备份
# ============================================================
if (-not $SkipBackup) {
    Write-Log "--- Backup ---"

    $backupName = "mempalace_backup_$(Get-Date -Format 'yyyyMMdd_HHmmss').zip"
    $backupPath = Join-Path $script:backupDir $backupName

    try {
        # 先尝试用 mempalace export 导出（如果可用）
        $exportPath = "$script:maintenanceDir\export_temp.json"
        try {
            & $mempBin export --output $exportPath 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0 -and (Test-Path $exportPath)) {
                Write-Log "Export successful: $exportPath"
            }
        } catch {
            Write-Log "WARN: Export via mempalace failed, falling back to zip" "WARN"
        }

        # Zip ChromaDB 数据目录
        try {
            Compress-Archive -Path $chromaDir -DestinationPath $backupPath -CompressionLevel Optimal -ErrorAction Stop
            $backupSize = (Get-Item $backupPath).Length
            $backupSizeMB = [math]::Round($backupSize / 1MB, 1)
            Write-Log "Backup created: $backupPath (${backupSizeMB}MB)"
        } catch {
            Write-Log "ERROR: Zip backup failed: $_" "ERROR"
        }

        # 清理导出临时文件
        if (Test-Path $exportPath) {
            Remove-Item $exportPath -Force -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Log "ERROR: Backup phase failed: $_" "ERROR"
    }

    # 清理旧备份（保留最近 7 天）
    try {
        $oldBackups = Get-ChildItem $script:backupDir -Filter "mempalace_backup_*.zip" -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-7) }
        foreach ($old in $oldBackups) {
            Remove-Item $old.FullName -Force -ErrorAction SilentlyContinue
            Write-Log "Removed old backup: $($old.Name)"
        }
        Write-Log "Backup rotation: removed $($oldBackups.Count) old backups (kept 7 days)"
    } catch {
        Write-Log "WARN: Backup rotation failed: $_" "WARN"
    }
} else {
    Write-Log "Backup skipped (--SkipBackup)"
}

# ============================================================
# 完成
# ============================================================

# 清理 30 天前的维护日志
try {
    Get-ChildItem "$script:maintenanceDir" -Filter "stale_report_*.txt" -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-30) } |
        Remove-Item -Force -ErrorAction SilentlyContinue
} catch {}

# 限制审计日志大小（保留最近 1000 条）
$auditTrail = "$script:maintenanceDir\audit_trail.jsonl"
if (Test-Path $auditTrail) {
    try {
        $lines = Get-Content $auditTrail -ErrorAction Stop
        if ($lines.Count -gt 1000) {
            $lines | Select-Object -Last 1000 | Set-Content $auditTrail -Encoding UTF8
        }
    } catch {}
}

Write-Log "========== MemPalace Maintenance Complete =========="
Write-Host "Maintenance complete. Log: $script:logFile"
