# MemPalace 每周深度清理脚本
# ==============================================================
# 建议通过 Windows Task Scheduler 每周日凌晨运行。
# 手动运行（预览模式）：pwsh -File mempal_weekly_cleanup.ps1 -DryRun -Verbose
# 手动运行（执行清理）：pwsh -File mempal_weekly_cleanup.ps1 -Verbose
#
# 注意：CLI 和 MCP tool 是两套接口。此脚本只用 CLI 命令。
# 功能：
#   1. mempalace sync --apply（清理孤儿 drawer）
#   2. 从 status 输出解析 wing 列表，对主力 wing 做抽样 search
#   3. ChromaDB 数据目录完整 zip 备份
#   4. 知识图谱状态通过 SQLite 文件校验
#   5. 生成周报

param(
    [switch]$DryRun,
    [switch]$Verbose
)

$ErrorActionPreference = "Continue"
$script:maintenanceDir = "$env:USERPROFILE\.mempalace\maintenance"
$script:weeklyDir = "$script:maintenanceDir\weekly"
$script:logFile = "$script:maintenanceDir\weekly_cleanup.log"

if (-not (Test-Path $script:weeklyDir)) {
    New-Item -ItemType Directory -Path $script:weeklyDir -Force | Out-Null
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

Write-Log "========== MemPalace Weekly Cleanup Start =========="

$mempBin = Get-MempalaceBin
if (-not $mempBin) {
    Write-Log "CRITICAL: mempalace CLI not found" "ERROR"
    exit 1
}

# 获取 palace 状态（用于解析 wing 列表和计数）
try {
    $statusOutput = & $mempBin status 2>&1 | Out-String
} catch {
    $statusOutput = "Status unavailable"
}

# 从 status 输出解析 wing 名列表
$wingNames = @()
$wingMatches = [regex]::Matches($statusOutput, 'WING:\s+(\S+)')
foreach ($m in $wingMatches) {
    $name = $m.Groups[1].Value
    if ($name -and $wingNames -notcontains $name) {
        $wingNames += $name
    }
}
Write-Log "Wings detected: $($wingNames -join ', ')"

# ============================================================
# 1. 孤儿清理（sync）
# ============================================================
Write-Log "--- Sync (orphan cleanup) ---"

# sync 命令：mempalace sync <dir> [--wing WING] [--apply]
# 对主项目目录做 sync
$projectDirs = @(
    "C:\Users\29302\Documents\trae_projects\stock_analyze6"
)

foreach ($projDir in $projectDirs) {
    if (-not (Test-Path $projDir)) {
        Write-Log "WARN: Project dir not found: $projDir" "WARN"
        continue
    }
    $projName = Split-Path $projDir -Leaf
    Write-Log "Syncing: $projName"

    if ($DryRun) {
        try {
            $syncOutput = & $mempBin sync $projDir --dry-run 2>&1 | Out-String
            Write-Log "Sync dry-run: $($syncOutput.Substring(0, [Math]::Min(500, $syncOutput.Length)))"
        } catch {
            Write-Log "WARN: Sync dry-run failed: $_" "WARN"
        }
    } else {
        try {
            $syncOutput = & $mempBin sync $projDir --apply 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0) {
                Write-Log "Sync complete for $projName"
                if ($syncOutput -match '(\d+)\s*(?:deleted|removed|pruned)') {
                    Write-Log "AUDIT: Deleted $($Matches[1]) orphan drawers from $projName"
                }
            } else {
                Write-Log "WARN: Sync exit code $LASTEXITCODE for $projName" "WARN"
            }
        } catch {
            Write-Log "WARN: Sync failed: $_" "WARN"
        }
    }
}

# ============================================================
# 2. 抽样去重检测
# ============================================================
Write-Log "--- Duplicate detection ---"

$dupReport = @()
$dupReportFile = "$script:weeklyDir\duplicate_report_$(Get-Date -Format 'yyyyMMdd').txt"

# 对每个 wing 用 search 做抽样检测
# 搜索 wing 中可能重复的高频内容片段
$checkQueries = @(
    @{Query="configuration settings parameters"; Desc="Config/参数"},
    @{Query="error fix bug resolution"; Desc="Bug修复"},
    @{Query="architecture design pattern"; Desc="架构设计"},
    @{Query="decision choose switch"; Desc="决策记录"}
)

foreach ($wing in $wingNames) {
    if ($wing -eq "_registry") { continue }
    Write-Log "Sampling wing: $wing"

    $dupReport += "=== Wing: $wing ==="

    foreach ($q in $checkQueries) {
        try {
            $searchOutput = & $mempBin search $q.Query --wing $wing --results 5 2>&1 | Out-String
            # 检查是否有高度相似的结果（前2条距离很接近）
            if ($searchOutput -match 'distance.*?([\d.]+).*?distance.*?([\d.]+)') {
                $d1 = [double]$Matches[1]
                $d2 = [double]$Matches[2]
                if ([Math]::Abs($d1 - $d2) -lt 0.05 -and $d1 -lt 0.5) {
                    $dupReport += "  [!] Potential duplicate in '$($q.Desc)': distances $d1 / $d2"
                }
            }
        } catch {
            # search 可能因为 wing 名不匹配而失败，跳过
        }
    }

    # 推荐手动审查命令
    $dupReport += "  Manual review: mempalace search '<keyword>' --wing $wing --results 10"
    $dupReport += ""
}

if ($dupReport.Count -gt 0) {
    $dupReport -join "`n" | Set-Content $dupReportFile -Encoding UTF8
    Write-Log "Duplicate check report saved: $dupReportFile"
}

# ============================================================
# 3. ChromaDB 完整 zip 备份
# ============================================================
Write-Log "--- Full backup ---"

$chromaDataPath = "$env:USERPROFILE\.mempalace\chroma_data"
$palacePath = "$env:USERPROFILE\.mempalace\palace"

$backupName = "weekly_backup_$(Get-Date -Format 'yyyyMMdd').zip"
$backupPath = Join-Path $script:weeklyDir $backupName

try {
    $sourcesToBackup = @()
    if (Test-Path $chromaDataPath) { $sourcesToBackup += $chromaDataPath }
    if (Test-Path $palacePath) { $sourcesToBackup += $palacePath }

    if ($DryRun) {
        Write-Log "[DRY RUN] Would backup $($sourcesToBackup.Count) directories to $backupName"
    } else {
        Compress-Archive -Path $sourcesToBackup -DestinationPath $backupPath `
            -CompressionLevel Optimal -Force -ErrorAction Stop
        $backupSize = (Get-Item $backupPath).Length
        $backupSizeMB = [math]::Round($backupSize / 1MB, 1)
        Write-Log "Full backup created: ${backupSizeMB}MB"

        # 保留最近 8 周
        Get-ChildItem $script:weeklyDir -Filter "weekly_backup_*.zip" -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            Select-Object -Skip 8 |
            Remove-Item -Force -ErrorAction SilentlyContinue
        Write-Log "Old weekly backups cleaned (kept 8)"
    }
} catch {
    Write-Log "WARN: Backup failed: $_" "WARN"
}

# ============================================================
# 4. 知识图谱 SQLite 校验
# ============================================================
Write-Log "--- Knowledge Graph check ---"

$kgPath = "$env:USERPROFILE\.mempalace\knowledge_graph.sqlite3"
if (Test-Path $kgPath) {
    try {
        $kgSize = (Get-Item $kgPath).Length
        $kgSizeMB = [math]::Round($kgSize / 1MB, 1)
        Write-Log "KG database size: ${kgSizeMB}MB"

        # 简单 SQLite 校验：检查表存在
        $sqlCheck = "SELECT COUNT(*) as cnt FROM triples;"
        $checkResult = & sqlite3 $kgPath $sqlCheck 2>&1
        if ($LASTEXITCODE -eq 0 -and $checkResult -match '\d+') {
            Write-Log "KG triples count: $($checkResult.Trim())"
        } else {
            Write-Log "WARN: KG SQLite check returned unexpected" "WARN"
        }
    } catch {
        Write-Log "WARN: KG check failed: $_" "WARN"
    }
} else {
    Write-Log "KG database not found (this is normal if KG not used)"
}

# ============================================================
# 5. 生成周报
# ============================================================
Write-Log "--- Weekly report ---"

$reportFile = "$script:weeklyDir\weekly_report_$(Get-Date -Format 'yyyyMMdd').txt"

# 从 status 提取关键指标
$drawerCount = if ($statusOutput -match '(\d[\d,]*)\s*drawers?') { $Matches[1] } else { "unknown" }
$wingCount = $wingNames.Count

$diskFree = try {
    $drive = Get-PSDrive -Name (Split-Path $env:USERPROFILE -Qualifier).TrimEnd(':')
    if ($drive) { "$([math]::Round($drive.Free / 1GB, 1)) GB" } else { "unknown" }
} catch { "unknown" }

$report = @"
MemPalace Weekly Report
=======================
Date: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
Mode: $(if ($DryRun) { "DRY RUN" } else { "LIVE" })

Summary:
  Total drawers: $drawerCount
  Wings: $wingCount ($($wingNames -join ', '))
  Disk free: $diskFree
  Sync: $(if ($DryRun) { "skipped" } else { "orphan cleanup applied" })
  Backup: $(if ($DryRun) { "skipped" } else { $backupName })
  KG: $(if (Test-Path $kgPath) { "present ($kgSizeMB MB)" } else { "not configured" })

Maintenance log: $script:maintenanceDir\maintenance.log
Audit trail: $script:maintenanceDir\audit_trail.jsonl
Duplicate report: $dupReportFile
"@

$report | Set-Content $reportFile -Encoding UTF8
Write-Log "Weekly report saved: $reportFile"

# 清理 90 天前的周报
try {
    Get-ChildItem $script:weeklyDir -Filter "weekly_report_*" -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-90) } |
        Remove-Item -Force -ErrorAction SilentlyContinue
} catch {}

Write-Log "========== MemPalace Weekly Cleanup Complete =========="
Write-Host "Weekly cleanup complete. Report: $reportFile"
