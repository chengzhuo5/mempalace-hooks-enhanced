# MemPalace 定时任务注册脚本
# ==============================================================
# 在 Windows Task Scheduler 中注册两个定时任务：
#   1. MemPalace Daily Maintenance — 每天 3:00 AM 运行
#   2. MemPalace Weekly Cleanup — 每周日 4:00 AM 运行
#
# 运行方式（管理员权限）：
#   pwsh -File mempal_schedule_tasks.ps1
#
# 查看任务：
#   schtasks /query /tn "MemPalace Daily Maintenance"
#   schtasks /query /tn "MemPalace Weekly Cleanup"
#
# 删除任务：
#   schtasks /delete /tn "MemPalace Daily Maintenance" /f
#   schtasks /delete /tn "MemPalace Weekly Cleanup" /f

param(
    [switch]$Remove,
    [switch]$Status
)

$ErrorActionPreference = "Stop"
$hooksDir = "$env:USERPROFILE\.claude\hooks"
$pwshPath = (Get-Command pwsh.exe -ErrorAction Stop).Source

if ($Status) {
    Write-Host "`n=== MemPalace Scheduled Tasks ==="
    schtasks /query /tn "MemPalace Daily Maintenance" 2>&1 | Select-String "Status|Next Run|Last Run"
    Write-Host ""
    schtasks /query /tn "MemPalace Weekly Cleanup" 2>&1 | Select-String "Status|Next Run|Last Run"
    Write-Host ""
    schtasks /query /tn "MemPalace Precompact Backup" 2>&1 | Select-String "Status|Next Run|Last Run"
    exit 0
}

if ($Remove) {
    Write-Host "Removing scheduled tasks..."
    schtasks /delete /tn "MemPalace Daily Maintenance" /f 2>&1 | Out-Null
    schtasks /delete /tn "MemPalace Weekly Cleanup" /f 2>&1 | Out-Null
    schtasks /delete /tn "MemPalace Precompact Backup" /f 2>&1 | Out-Null
    Write-Host "All MemPalace scheduled tasks removed."
    exit 0
}

Write-Host "Registering MemPalace scheduled tasks..."
Write-Host "PowerShell path: $pwshPath"
Write-Host "Hooks directory: $hooksDir"
Write-Host ""

# === 1. 每日维护 — 凌晨 3:00 ===
$dailyTaskName = "MemPalace Daily Maintenance"
$dailyScript = "$hooksDir\mempal_maintenance.ps1"
$dailyCommand = "-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$dailyScript`""

try {
    schtasks /create /tn $dailyTaskName /tr "$pwshPath $dailyCommand" `
        /sc daily /st 03:00 /ru $env:USERNAME /f 2>&1 | Out-Null
    Write-Host "[OK] Registered: $dailyTaskName (daily @ 03:00)"
} catch {
    Write-Host "[FAIL] $dailyTaskName : $_"
}

# === 2. 每周深度清理 — 周日 4:00 AM ===
$weeklyTaskName = "MemPalace Weekly Cleanup"
$weeklyScript = "$hooksDir\mempal_weekly_cleanup.ps1"
$weeklyCommand = "-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$weeklyScript`""

try {
    schtasks /create /tn $weeklyTaskName /tr "$pwshPath $weeklyCommand" `
        /sc weekly /d SUN /st 04:00 /ru $env:USERNAME /f 2>&1 | Out-Null
    Write-Host "[OK] Registered: $weeklyTaskName (weekly SUN @ 04:00)"
} catch {
    Write-Host "[FAIL] $weeklyTaskName : $_"
}

Write-Host ""
Write-Host "Done. Verify with: pwsh -File mempal_schedule_tasks.ps1 -Status"
Write-Host "Run manually: pwsh -File $hooksDir\mempal_maintenance.ps1 -Verbose"
