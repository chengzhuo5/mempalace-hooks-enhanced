# MemPalace SessionStart Hook — 自动注入项目上下文
# ==============================================================
# 每次新 session 启动时，自动搜索 palace 中与当前项目相关的记忆，
# 将搜索结果注入到 session 的第一轮对话中，让 AI 开箱即知项目背景。
#
# Claude Code 发送到 stdin 的 JSON：
#   session_id, cwd, hook_event_name, source
#
# 原理：用 mempalace search 搜当前工作目录的项目名 + 最近会话
# 返回的 top 记忆以纯文本注入 stdout，Claude Code 将其加入首轮上下文

param()

$ErrorActionPreference = "Stop"
$script:stateDir = "$env:USERPROFILE\.mempalace\hook_state"

if (-not (Test-Path $script:stateDir)) {
    New-Item -ItemType Directory -Path $script:stateDir -Force | Out-Null
}

# 健壮的 stdin 读取：先试 $input 自动变量(PowerShell管道), 再试 Console.In(进程级pipe)
$inputText = $null
try { $inputText = ($input | Out-String) } catch {}
if (-not $inputText -or $inputText.Trim().Length -eq 0) {
    try { $inputText = [Console]::In.ReadToEnd() } catch {}
}
if (-not $inputText -or $inputText.Trim().Length -eq 0) {
    Write-Output ""
    exit 0
}

# 解析 Claude Code 传入的 JSON
try {
    $hookData = $inputText | ConvertFrom-Json
} catch {
    Write-Output ""
    exit 0
}

$sessionId = if ($hookData.session_id) { $hookData.session_id } else { "unknown" }
$cwd = if ($hookData.cwd) { $hookData.cwd } else { $PWD.Path }

# 从路径提取项目名
$projectName = Split-Path $cwd -Leaf

# 查找 mempalace CLI
$mempalaceBin = "$env:USERPROFILE\.local\bin\mempalace.exe"
if (-not (Test-Path $mempalaceBin)) {
    Write-Output ""
    exit 0
}

# 搜索最近记忆：项目名 + 最近文件（带超时保护，冷启动 ONNX 模型可能需要 10-15s）
$searchTexts = [System.Collections.ArrayList]::new()

try {
    $job = Start-Job -Name "mempal_sess_search1" -ScriptBlock {
        param($bin, $query)
        & $bin search $query --results 5 2>$null | Out-String
    } -ArgumentList $mempalaceBin, $projectName

    $projectResult = Wait-Job $job -Timeout 20 | Receive-Job
    Remove-Job $job -Force -ErrorAction SilentlyContinue
    if ($projectResult -and $projectResult.Trim().Length -gt 0) {
        [void]$searchTexts.Add($projectResult.Trim())
    }
} catch {
    # 搜索超时或失败，不阻塞
}

try {
    $job2 = Start-Job -Name "mempal_sess_search2" -ScriptBlock {
        param($bin, $query)
        & $bin search $query --results 3 2>$null | Out-String
    } -ArgumentList $mempalaceBin, "recent decisions patterns architecture"

    $recentResult = Wait-Job $job2 -Timeout 20 | Receive-Job
    Remove-Job $job2 -Force -ErrorAction SilentlyContinue
    if ($recentResult -and $recentResult.Trim().Length -gt 0) {
        [void]$searchTexts.Add($recentResult.Trim())
    }
} catch {
    # 静默失败
}

# 如果没有搜到任何东西，不注入
if ($searchTexts.Count -eq 0) {
    Write-Output ""
    exit 0
}

# 构建注入文本
$joinedResults = ($searchTexts -join "`n---`n")
$injectedContext = "[MemPalace 记忆恢复] 以下是之前工作会话中的关键上下文——`n`n项目: $projectName ($cwd)`n`n$joinedResults`n`n---`n以上是基于 palace 记忆的项目上下文。请在回答时参考这些信息。"

# 输出到 stdout，Claude Code 会将其作为系统上下文注入
Write-Output $injectedContext
