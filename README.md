# OpenClaw Growth Engine

OpenClaw 系统自生长引擎 — 通过多层消化循环，让 agent 系统从自身的操作经验中持续学习和优化。

## 核心思路

系统每天产生大量操作数据（session 对话、tool calls、错误日志），但这些数据过去只是躺在磁盘上。Growth Engine 通过不断调用 Claude Code CLI 分析这些数据，在不同粒度上反复追问同一个问题：**哪里可以优化？**

## 多层消化循环

```
L0 — Session Digest     每个 session 单独分析，找优化点
 ↓ 积累 10 个
L1 — Pattern Synthesis   跨 session 找模式，发现系统性问题
 ↓ 积累 3 个
L2 — Optimization Review 复盘已有优化是否有效，规划下一步
 ↓ 14 天
L3 — Architecture Review 架构级审视，agent/skill/cron 全局评估
 ↓ 30 天
L-1 — Meta Optimization  优化 Growth Engine 自身（prompt 自我进化）
```

每层的产出是上层的输入。低层高频，高层低频。

## 依赖

- OpenClaw (`~/.openclaw/` 已配置)
- `cc-dispatch.sh` (OpenClaw CC 调度脚本)
- Claude Code CLI (`claude`)
- `crontab` (系统级)

## 安装

```bash
git clone https://github.com/SherlockHems/openclaw-growth.git
cd openclaw-growth
bash install.sh
```

install.sh 会：
1. 创建 `~/.openclaw/growth/` 目录结构
2. 复制 prompt 文件和引擎脚本
3. 安装 CC profile
4. 添加系统 crontab 条目

## 使用

```bash
# 查看状态
~/.openclaw/growth/growth-engine.sh status

# 手动消化单个 session
~/.openclaw/growth/growth-engine.sh L0 ~/.openclaw/agents/alice/sessions/xxx.jsonl

# 批量扫描未消化的 session
~/.openclaw/growth/growth-engine.sh sweep --limit 20

# 手动触发各层分析
~/.openclaw/growth/growth-engine.sh L1
~/.openclaw/growth/growth-engine.sh L2
~/.openclaw/growth/growth-engine.sh L3
~/.openclaw/growth/growth-engine.sh L-1

# 检查并触发级联
~/.openclaw/growth/growth-engine.sh cascade
```

## 自动调度

安装后 crontab 自动添加：

| 时间 | 命令 | 说明 |
|------|------|------|
| 03:00 | `sweep --limit 20` | 消化最多 20 个未处理 session |
| 07:00 | `cascade` | 检查级联条件，自动触发上层分析 |

可选：添加 Meta 监督任务到 OpenClaw cron（见 `meta-growth-monitor.json`），每天 08:30 由 meta agent 检查 Growth Engine 运行状态。

## 文件结构

```
~/.openclaw/growth/
  growth-engine.sh              # 主引擎脚本
  growth-engine.log             # 运行日志
  .digested-sessions            # 已消化 session 列表
  prompts/
    L0-session-digest.md        # L0 prompt（含 {{}} 模板变量）
    L1-pattern-synthesis.md
    L2-optimization-review.md
    L3-architecture-review.md
    L-1-meta-optimization.md
    archive/                    # L-1 修改 prompt 前的备份
  L0-digests/                   # L0 产出
  L1-patterns/                  # L1 产出
  L2-reviews/                   # L2 产出
  L3-architecture/              # L3 产出
  L-1-meta/                     # L-1 产出
  actions/                      # 优化行动记录

~/.openclaw/cc-config/profiles/growth/
  CLAUDE.md                     # Growth CC 的身份和权限
```

## 与 memory-lancedb-pro 的关系

Growth Engine 不替代 memory-lancedb-pro，而是在其之上工作：

- **memory-lancedb-pro** = 存储和检索层（海马体）
- **Growth Engine** = 分析和决策层（前额叶）

Growth Engine 的分析产物（操作智慧、模式发现）可以写入 memory-lancedb-pro，
使所有 agent 在 `memory_recall` 时自动获益。

## L-1: 自我进化

L-1 层是 Growth Engine 独有的设计 — 它分析 Growth Engine 自身的产出质量，
并有权修改自己的 prompt 模板。这意味着系统不仅在优化自己的操作，
连优化的方法本身也在持续进化。

## License

MIT
