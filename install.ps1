# MemPalace Hooks Enhanced — 一键安装脚本
# ==============================================================
# 用法：.\install.ps1                    安装到当前用户
#       .\install.ps1 -DryRun            预览（不实际操作）
#       .\install.ps1 -Uninstall         卸载 hooks
#       .\install.ps1 -SkipScheduler     跳过定时任务注册

param(
    [switch]$DryRun,
    [switch]$Uninstall,
    [switch]$SkipScheduler
)

$ErrorActionPreference = "Stop"
$script:srcHooks = Join-Path $PSScriptRoot "hooks"
$script:dstHooks = "$env:USERPROFILE\.claude\hooks"
$script:settingsPath = "$env:USERPROFILE\.claude\settings.json"

Write-Host "============================================"
Write-Host "  MemPalace Hooks Enhanced Installer"
Write-Host "============================================"
Write-Host ""

if ($Uninstall) {
    Write-Host "Uninstalling..."
    $files = @(
        "mempal_session_start_hook.ps1",
        "mempal_save_hook_v2.ps1",
        "mempal_session_end_hook.ps1",
        "mempal_precompact_hook.ps1",
        "mempal_maintenance.ps1",
        "mempal_weekly_cleanup.ps1",
        "mempal_schedule_tasks.ps1"
    )
    foreach ($f in $files) {
        $p = Join-Path $script:dstHooks $f
        if (Test-Path $p) {
            Remove-Item $p -Force
            Write-Host "  Removed: $f"
        }
    }
    Write-Host ""
    Write-Host "Hooks removed from $script:dstHooks"
    Write-Host "NOTE: settings.json hooks section must be cleaned manually."
    Write-Host "NOTE: Scheduled tasks must be removed manually via:"
    Write-Host "  schtasks /delete /tn 'MemPalace Daily Maintenance' /f"
    Write-Host "  schtasks /delete /tn 'MemPalace Weekly Cleanup' /f"
    exit 0
}

# === Step 1: 复制 hook 脚本 ===
Write-Host "[1/3] Copying hook scripts..."

if (-not (Test-Path $script:srcHooks)) {
    Write-Host "ERROR: hooks/ directory not found at $script:srcHooks" -ForegroundColor Red
    exit 1
}

if (-not (Test-Path $script:dstHooks)) {
    if ($DryRun) {
        Write-Host "  [DRY RUN] Would create: $script:dstHooks"
    } else {
        New-Item -ItemType Directory -Path $script:dstHooks -Force | Out-Null
    }
}

$hookFiles = Get-ChildItem $script:srcHooks -Filter "*.ps1" -File
foreach ($f in $hookFiles) {
    $dst = Join-Path $script:dstHooks $f.Name
    if ($DryRun) {
        Write-Host "  [DRY RUN] Would copy: $($f.Name)"
    } else {
        Copy-Item $f.FullName $dst -Force
        Write-Host "  Copied: $($f.Name)"
    }
}

Write-Host ""

# === Step 2: 注册 settings.json hooks ===
Write-Host "[2/3] Registering hooks in settings.json..."

if (Test-Path $script:settingsPath) {
    if ($DryRun) {
        Write-Host "  [DRY RUN] Would update settings.json"
    } else {
        try {
            $settings = Get-Content $script:settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable

            if (-not $settings.hooks) { $settings.hooks = @{} }

            # SessionStart: 追加 mempalace hook entry
            $ssStartEntry = @{
                matcher = ""
                hooks = @(
                    @{
                        type = "command"
                        command = "pwsh -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$script:dstHooks\mempal_session_start_hook.ps1`""
                        timeout = 30
                    }
                )
            }

            if (-not $settings.hooks.SessionStart) {
                $settings.hooks.SessionStart = @($ssStartEntry)
            } else {
                $exists = $false
                foreach ($entry in $settings.hooks.SessionStart) {
                    foreach ($h in $entry.hooks) {
                        if ($h.command -like "*mempal_session_start*") { $exists = $true }
                    }
                }
                if (-not $exists) {
                    $settings.hooks.SessionStart += $ssStartEntry
                }
            }

            # Stop: 替换旧的 mempal_stop_hook 为 v2
            $stopEntry = @{
                matcher = "*"
                hooks = @(
                    @{
                        type = "command"
                        command = "pwsh -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$script:dstHooks\mempal_save_hook_v2.ps1`""
                        timeout = 30
                    }
                )
            }

            if (-not $settings.hooks.Stop) {
                $settings.hooks.Stop = @($stopEntry)
            } else {
                $replaced = $false
                foreach ($entry in $settings.hooks.Stop) {
                    for ($i = 0; $i -lt $entry.hooks.Count; $i++) {
                        if ($entry.hooks[$i].command -like "*mempal_stop*" -or $entry.hooks[$i].command -like "*mempal_save*") {
                            $entry.hooks[$i] = $stopEntry.hooks[0]
                            $replaced = $true
                        }
                    }
                }
                if (-not $replaced) {
                    $settings.hooks.Stop[0].hooks += $stopEntry.hooks[0]
                }
            }

            # SessionEnd
            $seEntry = @{
                hooks = @(
                    @{
                        type = "command"
                        command = "pwsh -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$script:dstHooks\mempal_session_end_hook.ps1`""
                        timeout = 10
                    }
                )
            }

            if (-not $settings.hooks.SessionEnd) {
                $settings.hooks.SessionEnd = @($seEntry)
            } else {
                $exists = $false
                foreach ($entry in $settings.hooks.SessionEnd) {
                    foreach ($h in $entry.hooks) {
                        if ($h.command -like "*mempal_session_end*") { $exists = $true }
                    }
                }
                if (-not $exists) {
                    $settings.hooks.SessionEnd += $seEntry
                }
            }

            # PreCompact: 替换旧版
            $pcEntry = @{
                type = "command"
                command = "pwsh -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$script:dstHooks\mempal_precompact_hook.ps1`""
                timeout = 30
            }

            if (-not $settings.hooks.PreCompact) {
                $settings.hooks.PreCompact = @(@{ hooks = @($pcEntry) })
            } else {
                foreach ($entry in $settings.hooks.PreCompact) {
                    for ($i = 0; $i -lt $entry.hooks.Count; $i++) {
                        if ($entry.hooks[$i].command -like "*mempal_precompact*") {
                            $entry.hooks[$i] = $pcEntry
                        }
                    }
                }
            }

            # 备份原文件，保存新文件
            $backupPath = $script:settingsPath -replace '\.json$', '.backup.json'
            Copy-Item $script:settingsPath $backupPath -Force
            $settings | ConvertTo-Json -Depth 10 | Set-Content $script:settingsPath -Encoding UTF8
            Write-Host "  settings.json updated (backup: $backupPath)"
        } catch {
            Write-Host "  WARN: Could not update settings.json: $_" -ForegroundColor Yellow
            Write-Host "  Please manually merge the hook entries from settings-hooks-template.json"
        }
    }
} else {
    Write-Host "  WARN: $script:settingsPath not found" -ForegroundColor Yellow
}

Write-Host ""

# === Step 3: 注册定时任务 ===
Write-Host "[3/3] Scheduling maintenance tasks..."

if ($SkipScheduler) {
    Write-Host "  Skipped (--SkipScheduler)"
} elseif ($DryRun) {
    Write-Host "  [DRY RUN] Would register: MemPalace Daily Maintenance (daily 3:00 AM)"
    Write-Host "  [DRY RUN] Would register: MemPalace Weekly Cleanup (weekly SUN 4:00 AM)"
} else {
    $schedulerScript = Join-Path $script:srcHooks "mempal_schedule_tasks.ps1"
    if (Test-Path $schedulerScript) {
        & pwsh -NoProfile -ExecutionPolicy Bypass -File $schedulerScript 2>&1 | Out-Null
        Write-Host "  Scheduled tasks registered"
    } else {
        Write-Host "  WARN: scheduler script not found" -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "============================================"
if ($DryRun) {
    Write-Host "  DRY RUN complete. Run without -DryRun to install."
} else {
    Write-Host "  Installation complete!"
    Write-Host ""
    Write-Host "  Next steps:"
    Write-Host "  1. Restart Claude Code to activate hooks"
    Write-Host "  2. Verify: $script:dstHooks\mempal_maintenance.ps1 -Verbose -SkipBackup"
}
Write-Host "============================================"
