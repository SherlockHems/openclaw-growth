#!/usr/bin/env bash
# ============================================================================
# OpenClaw Growth Engine — Installer
#
# 用法:
#   curl -sL <repo>/install.sh | bash
#   或
#   git clone <repo> && cd openclaw-growth && bash install.sh
# ============================================================================

set -euo pipefail

OPENCLAW_DIR="${OPENCLAW_DIR:-$HOME/.openclaw}"
GROWTH_DIR="$OPENCLAW_DIR/growth"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

log() { echo "[install] $*"; }

# === 前置检查 ===

if [[ ! -d "$OPENCLAW_DIR" ]]; then
    echo "ERROR: OpenClaw directory not found at $OPENCLAW_DIR"
    echo "Set OPENCLAW_DIR env var if installed elsewhere."
    exit 1
fi

if [[ ! -f "$OPENCLAW_DIR/bin/cc-dispatch.sh" ]]; then
    echo "ERROR: cc-dispatch.sh not found. Growth Engine requires CC dispatch."
    exit 1
fi

# === 创建目录 ===

log "Creating directories..."
mkdir -p "$GROWTH_DIR"/{prompts,prompts/archive,L0-digests,L1-patterns,L2-reviews,L3-architecture,L-1-meta,actions}
mkdir -p "$OPENCLAW_DIR/cc-config/profiles/growth"

# === 复制文件 ===

log "Installing growth-engine.sh..."
cp "$SCRIPT_DIR/growth-engine.sh" "$GROWTH_DIR/growth-engine.sh"
chmod +x "$GROWTH_DIR/growth-engine.sh"

log "Installing prompts..."
cp "$SCRIPT_DIR/prompts/"*.md "$GROWTH_DIR/prompts/"

log "Installing CC profile..."
cp "$SCRIPT_DIR/cc-profile/CLAUDE.md" "$OPENCLAW_DIR/cc-config/profiles/growth/CLAUDE.md"

# === 初始化状态文件 ===

touch "$GROWTH_DIR/.digested-sessions"

# === 安装系统 crontab ===

log "Checking crontab..."
EXISTING_CRON=$(crontab -l 2>/dev/null || true)

if echo "$EXISTING_CRON" | grep -q "growth-engine"; then
    log "Growth Engine cron entries already exist, skipping crontab setup."
else
    log "Adding Growth Engine cron entries..."
    (echo "$EXISTING_CRON"; cat <<EOF

# ===== OpenClaw Growth Engine =====
# L0 sweep: 每天凌晨 3 点消化未处理的 session（每次最多 20 个）
0 3 * * * /bin/bash $GROWTH_DIR/growth-engine.sh sweep --limit 20 >> $GROWTH_DIR/growth-engine.log 2>&1

# Cascade: 每天早上 7 点检查级联触发（自动运行 L1/L2/L3/L-1）
0 7 * * * /bin/bash $GROWTH_DIR/growth-engine.sh cascade >> $GROWTH_DIR/growth-engine.log 2>&1
EOF
    ) | crontab -
    log "Crontab updated."
fi

# === 提示添加 meta 监督任务 ===

log ""
log "============================================"
log "  Installation complete!"
log "============================================"
log ""
log "Files installed:"
log "  $GROWTH_DIR/growth-engine.sh"
log "  $GROWTH_DIR/prompts/L0-session-digest.md"
log "  $GROWTH_DIR/prompts/L1-pattern-synthesis.md"
log "  $GROWTH_DIR/prompts/L2-optimization-review.md"
log "  $GROWTH_DIR/prompts/L3-architecture-review.md"
log "  $GROWTH_DIR/prompts/L-1-meta-optimization.md"
log "  $OPENCLAW_DIR/cc-config/profiles/growth/CLAUDE.md"
log ""
log "Cron jobs (system crontab):"
log "  03:00 — sweep: digest up to 20 sessions"
log "  07:00 — cascade: trigger L1/L2/L3/L-1 as needed"
log ""
log "Quick start:"
log "  $GROWTH_DIR/growth-engine.sh status"
log "  $GROWTH_DIR/growth-engine.sh sweep --limit 5"
log ""
log "Optional: Add meta monitoring cron job to OpenClaw:"
log "  See meta-growth-monitor.json for the job definition"
log "  Add it to $OPENCLAW_DIR/cron/jobs.json manually"
log ""
