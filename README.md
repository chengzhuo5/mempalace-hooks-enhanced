# MemPalace Hooks Enhanced

为 [MemPalace](https://github.com/MemPalace/mempalace) 补齐缺失功能的 PowerShell 外挂脚本集合，不修改 mempalace 源码，不影响后续更新。

## 补齐了什么

| Hook | 脚本 | 功能 |
|------|------|------|
| **SessionStart** | `mempal_session_start_hook.ps1` | 自动搜索 palace 记忆，注入项目上下文到新 session |
| **Stop** | `mempal_save_hook_v2.ps1` | 每 15 轮对话自动 mine transcript（替换 mempalace 自带的简化版） |
| **SessionEnd** | `mempal_session_end_hook.ps1` | 会话退出前最后一次 mine + 日记收尾 |
| **PreCompact** | `mempal_precompact_hook.ps1` | 压缩前紧急保存 + ChromaDB 快速备份 |

| 维护脚本 | 功能 |
|----------|------|
| `mempal_maintenance.ps1` | 每日维护：健康检查 + 状态快照 + 审计变化 + 旧内容扫描 + ChromaDB zip 备份 |
| `mempal_weekly_cleanup.ps1` | 每周深度清理：sync 去孤儿 drawer + 抽样去重 + 完整备份 + KG 校验 + 周报 |
| `mempal_schedule_tasks.ps1` | Windows Task Scheduler 注册器（每日凌晨 3:00 + 每周日 4:00） |

### vs 原生 mempalace

| 特性 | 原生 mempalace | 安装本仓库后 |
|------|:---:|:---:|
| PreCompact 保存 | ✅ | ✅ + 备份 |
| Stop 保存 | ⚠ 简化版 | ✅ v2（15 轮间隔 + 自动 mine） |
| SessionStart 上下文注入 | ❌ | ✅ |
| SessionEnd 收尾 | ❌ | ✅ |
| 每日健康检查 | ❌ | ✅ |
| 每周深度清理 | ❌ | ✅ |
| ChromaDB 定期备份 | ❌ | ✅ |
| 审计追踪 | ❌ | ✅ |

## 安装

### 前置条件

- Windows 10/11 + PowerShell 7+
- [MemPalace](https://github.com/MemPalace/mempalace) 已安装且 `mempalace` 在 PATH 中

### 一键安装

```powershell
git clone https://github.com/YOUR_USER/mempalace-hooks-enhanced.git
cd mempalace-hooks-enhanced
.\install.ps1
```

install.ps1 会自动：
1. 复制 7 个脚本到 `~/.claude/hooks/`
2. 在 `~/.claude/settings.json` 中注册 4 个 hooks
3. 注册 Windows 定时任务（每日维护 + 每周清理）

### 手动安装

如果不想用自动脚本，手动复制 hooks 目录下的所有 `.ps1` 到 `~/.claude/hooks/`，然后参照 `settings-hooks-template.json` 手动编辑 `~/.claude/settings.json`。

## 定时任务

```powershell
# 注册（需管理员权限）
.\hooks\mempal_schedule_tasks.ps1

# 查看状态
.\hooks\mempal_schedule_tasks.ps1 -Status

# 删除
.\hooks\mempal_schedule_tasks.ps1 -Remove

# 手动运行
.\hooks\mempal_maintenance.ps1 -Verbose
.\hooks\mempal_weekly_cleanup.ps1 -DryRun -Verbose
```

## 配置

| 环境变量 | 默认值 | 说明 |
|----------|--------|------|
| `MEMPAL_VERBOSE` | `false` | `true` 时 Stop hook 阻塞 AI 写日记（否则静默保存） |
| `MEMPAL_DIR` | 空 | 额外的项目目录，每次保存时同步 mine |

## 兼容性

- 只依赖 mempalace CLI 的稳定命令（`search`/`mine`/`sync`/`status`/`hook run`）
- 不修改 mempalace 源码，不影响 `uv tool install mempalace` 更新
- 所有 hook 脚本使用 PowerShell，不需要 extra deps

## License

MIT
