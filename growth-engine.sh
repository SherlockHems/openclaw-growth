#!/usr/bin/env bash
# ============================================================================
# Growth Engine — OpenClaw 系统自生长引擎
#
# 多层消化循环：通过不断调用 Claude Code 分析操作记录来优化系统
#
# 用法:
#   growth-engine.sh L0 <session_path>   — 消化单个 session
#   growth-engine.sh L1                  — 跨 session 模式分析
#   growth-engine.sh L2                  — 优化复盘
#   growth-engine.sh L3                  — 架构审视
#   growth-engine.sh L-1                 — 元优化（优化优化本身）
#   growth-engine.sh sweep               — 扫描所有未消化的 session
#   growth-engine.sh sweep --limit N     — 扫描，限制最多 N 个
#   growth-engine.sh status              — 查看各层状态
# ============================================================================

set -euo pipefail

# === 配置 ===

OPENCLAW_DIR="$HOME/.openclaw"
GROWTH_DIR="$OPENCLAW_DIR/growth"
DISPATCH="$OPENCLAW_DIR/bin/cc-dispatch.sh"
AGENTS_DIR="$OPENCLAW_DIR/agents"
PROMPTS_DIR="$GROWTH_DIR/prompts"
DIGESTED_FILE="$GROWTH_DIR/.digested-sessions"
STATE_FILE="$GROWTH_DIR/.state.json"

# CC 调度参数
CC_PROFILE="growth"
CC_WORKING_DIR="$OPENCLAW_DIR"
L0_TIMEOUT=20    # 分钟
L1_TIMEOUT=40
L2_TIMEOUT=40
L3_TIMEOUT=60
L_NEG1_TIMEOUT=60

# 级联阈值
L1_TRIGGER_COUNT=10      # 多少个新 L0 digest 触发 L1
L2_TRIGGER_COUNT=3       # 多少个新 L1 pattern 触发 L2
L2_TRIGGER_DAYS=7        # 或者多少天没跑 L2
L3_TRIGGER_DAYS=14       # 多少天没跑 L3
L_NEG1_TRIGGER_DAYS=30   # 多少天没跑 L-1

# session 最小大小（字节），太小的 session 跳过
MIN_SESSION_SIZE=5000

# === 工具函数 ===

log() { echo "[growth-engine] $(date '+%Y-%m-%d %H:%M:%S') $*"; }
err() { log "ERROR: $*" >&2; }

ensure_dirs() {
    mkdir -p "$GROWTH_DIR"/{L0-digests,L1-patterns,L2-reviews,L3-architecture,L-1-meta,actions}
    mkdir -p "$PROMPTS_DIR/archive"
    touch "$DIGESTED_FILE"
}

today() { date '+%Y-%m-%d'; }
now_ts() { date '+%Y%m%d-%H%M%S'; }

# 从 session 路径提取 agent ID
# 输入: ~/.openclaw/agents/alice/sessions/abc123.jsonl
# 输出: alice
extract_agent_id() {
    local path="$1"
    echo "$path" | sed -n 's|.*/agents/\([^/]*\)/sessions/.*|\1|p'
}

# 从 session 路径提取 session ID（不含 .jsonl 后缀）
extract_session_id() {
    local path="$1"
    basename "$path" .jsonl
}

# 获取目录中最新文件的修改日期（天数前）
days_since_latest() {
    local dir="$1"
    local latest
    latest=$(find "$dir" -name '*.md' -type f -print0 2>/dev/null | xargs -0 ls -t 2>/dev/null | head -1)
    if [[ -z "$latest" ]]; then
        echo 9999  # 从未运行过
        return
    fi
    local latest_ts
    latest_ts=$(stat -f '%m' "$latest" 2>/dev/null || stat -c '%Y' "$latest" 2>/dev/null)
    local now_ts
    now_ts=$(date '+%s')
    echo $(( (now_ts - latest_ts) / 86400 ))
}

# 计算自上次某层运行以来，下层新增了多少文件
count_new_files_since() {
    local check_dir="$1"    # 要计数的目录
    local ref_dir="$2"      # 参考目录（用最新文件的时间作为基准）
    local ref_latest
    ref_latest=$(find "$ref_dir" -name '*.md' -type f -print0 2>/dev/null | xargs -0 ls -t 2>/dev/null | head -1)
    if [[ -z "$ref_latest" ]]; then
        # 参考目录为空，所有文件都算新的
        find "$check_dir" -name '*.md' -type f 2>/dev/null | wc -l | tr -d ' '
        return
    fi
    # 比 ref_latest 更新的文件数量
    find "$check_dir" -name '*.md' -type f -newer "$ref_latest" 2>/dev/null | wc -l | tr -d ' '
}

# === L0: Session Digest ===

run_l0() {
    local session_path="$1"

    if [[ ! -f "$session_path" ]]; then
        err "Session file not found: $session_path"
        return 1
    fi

    local agent_id
    agent_id=$(extract_agent_id "$session_path")
    local session_id
    session_id=$(extract_session_id "$session_path")
    local date_str
    date_str=$(today)
    local output_path="$GROWTH_DIR/L0-digests/${agent_id}-${date_str}-${session_id:0:8}.md"
    local task_id="growth-L0-${agent_id}-$(now_ts)"

    # 检查是否已消化
    if grep -q "$session_id" "$DIGESTED_FILE" 2>/dev/null; then
        log "Session $session_id already digested, skipping"
        return 0
    fi

    log "L0: Digesting session $session_id (agent: $agent_id)"

    # 生成 prompt：模板 + 参数注入
    local prompt_file
    prompt_file=$(mktemp /tmp/growth-L0-XXXXXX.md)

    sed \
        -e "s|{{SESSION_PATH}}|${session_path}|g" \
        -e "s|{{AGENT_ID}}|${agent_id}|g" \
        -e "s|{{SESSION_ID}}|${session_id}|g" \
        -e "s|{{OUTPUT_PATH}}|${output_path}|g" \
        -e "s|{{DATE}}|${date_str}|g" \
        "$PROMPTS_DIR/L0-session-digest.md" > "$prompt_file"

    # 调度 CC
    "$DISPATCH" \
        --task-id "$task_id" \
        --profile "$CC_PROFILE" \
        --working-dir "$CC_WORKING_DIR" \
        --prompt-file "$prompt_file" \
        --timeout "$L0_TIMEOUT"

    # 记录已消化
    echo "$session_id" >> "$DIGESTED_FILE"

    rm -f "$prompt_file"
    log "L0: Dispatched $task_id"
}

# === L1: Pattern Synthesis ===

run_l1() {
    local date_str
    date_str=$(today)
    local task_id="growth-L1-$(now_ts)"

    log "L1: Running pattern synthesis"

    # L1 prompt 中的日期替换
    local prompt_file
    prompt_file=$(mktemp /tmp/growth-L1-XXXXXX.md)
    sed "s|{{DATE}}|${date_str}|g" "$PROMPTS_DIR/L1-pattern-synthesis.md" > "$prompt_file"

    "$DISPATCH" \
        --task-id "$task_id" \
        --profile "$CC_PROFILE" \
        --working-dir "$CC_WORKING_DIR" \
        --prompt-file "$prompt_file" \
        --timeout "$L1_TIMEOUT"

    rm -f "$prompt_file"
    log "L1: Dispatched $task_id"
}

# === L2: Optimization Review ===

run_l2() {
    local date_str
    date_str=$(today)
    local task_id="growth-L2-$(now_ts)"

    log "L2: Running optimization review"

    local prompt_file
    prompt_file=$(mktemp /tmp/growth-L2-XXXXXX.md)
    sed "s|{{DATE}}|${date_str}|g" "$PROMPTS_DIR/L2-optimization-review.md" > "$prompt_file"

    "$DISPATCH" \
        --task-id "$task_id" \
        --profile "$CC_PROFILE" \
        --working-dir "$CC_WORKING_DIR" \
        --prompt-file "$prompt_file" \
        --timeout "$L2_TIMEOUT"

    rm -f "$prompt_file"
    log "L2: Dispatched $task_id"
}

# === L3: Architecture Review ===

run_l3() {
    local date_str
    date_str=$(today)
    local task_id="growth-L3-$(now_ts)"

    log "L3: Running architecture review"

    local prompt_file
    prompt_file=$(mktemp /tmp/growth-L3-XXXXXX.md)
    sed "s|{{DATE}}|${date_str}|g" "$PROMPTS_DIR/L3-architecture-review.md" > "$prompt_file"

    "$DISPATCH" \
        --task-id "$task_id" \
        --profile "$CC_PROFILE" \
        --working-dir "$CC_WORKING_DIR" \
        --prompt-file "$prompt_file" \
        --timeout "$L3_TIMEOUT"

    rm -f "$prompt_file"
    log "L3: Dispatched $task_id"
}

# === L-1: Meta Optimization ===

run_l_neg1() {
    local date_str
    date_str=$(today)
    local task_id="growth-L-1-$(now_ts)"

    log "L-1: Running meta optimization"

    local prompt_file
    prompt_file=$(mktemp /tmp/growth-L-1-XXXXXX.md)
    sed "s|{{DATE}}|${date_str}|g" "$PROMPTS_DIR/L-1-meta-optimization.md" > "$prompt_file"

    "$DISPATCH" \
        --task-id "$task_id" \
        --profile "$CC_PROFILE" \
        --working-dir "$CC_WORKING_DIR" \
        --prompt-file "$prompt_file" \
        --timeout "$L_NEG1_TIMEOUT"

    rm -f "$prompt_file"
    log "L-1: Dispatched $task_id"
}

# === Sweep: 扫描未消化的 session ===

sweep() {
    local limit=${1:-0}  # 0 = no limit
    local count=0
    local skipped=0
    local dispatched=0

    log "Sweep: Scanning for undigested sessions (limit: ${limit:-unlimited})"

    for agent_dir in "$AGENTS_DIR"/*/; do
        local agent_id
        agent_id=$(basename "$agent_dir")
        local sessions_dir="$agent_dir/sessions"

        [[ -d "$sessions_dir" ]] || continue

        for session_file in "$sessions_dir"/*.jsonl; do
            [[ -f "$session_file" ]] || continue

            local session_id
            session_id=$(extract_session_id "$session_file")

            # 跳过已消化的
            if grep -q "$session_id" "$DIGESTED_FILE" 2>/dev/null; then
                continue
            fi

            # 跳过已删除的
            if [[ -f "${session_file}.deleted" ]]; then
                skipped=$((skipped + 1))
                continue
            fi

            # 跳过太小的 session
            local size
            size=$(wc -c < "$session_file" 2>/dev/null || echo 0)
            if [[ "$size" -lt "$MIN_SESSION_SIZE" ]]; then
                skipped=$((skipped + 1))
                continue
            fi

            # 检查限制
            if [[ "$limit" -gt 0 && "$dispatched" -ge "$limit" ]]; then
                log "Sweep: Hit limit ($limit), stopping"
                break 2
            fi

            run_l0 "$session_file"
            dispatched=$((dispatched + 1))
            count=$((count + 1))

            # L0 是后台任务，加个短间隔避免并发太高
            sleep 2
        done
    done

    log "Sweep: Done. Dispatched: $dispatched, Skipped: $skipped"
}

# === Cascade Check: 检查是否应该触发上层 ===

check_cascade() {
    log "Checking cascade triggers..."

    # L0 → L1
    local new_l0
    new_l0=$(count_new_files_since "$GROWTH_DIR/L0-digests" "$GROWTH_DIR/L1-patterns")
    local days_l1
    days_l1=$(days_since_latest "$GROWTH_DIR/L1-patterns")
    if [[ "$new_l0" -ge "$L1_TRIGGER_COUNT" ]] || \
       { [[ "$days_l1" -ge 1 ]] && [[ "$new_l0" -ge 3 ]]; }; then
        log "Cascade: L1 triggered (new L0 digests: $new_l0, days since L1: $days_l1)"
        run_l1
    fi

    # L1 → L2
    local new_l1
    new_l1=$(count_new_files_since "$GROWTH_DIR/L1-patterns" "$GROWTH_DIR/L2-reviews")
    local days_l2
    days_l2=$(days_since_latest "$GROWTH_DIR/L2-reviews")
    if [[ "$new_l1" -ge "$L2_TRIGGER_COUNT" ]] || \
       { [[ "$days_l2" -ge "$L2_TRIGGER_DAYS" ]] && [[ "$new_l1" -ge 1 ]]; }; then
        log "Cascade: L2 triggered (new L1 patterns: $new_l1, days since L2: $days_l2)"
        run_l2
    fi

    # L2 → L3
    local days_l3
    days_l3=$(days_since_latest "$GROWTH_DIR/L3-architecture")
    if [[ "$days_l3" -ge "$L3_TRIGGER_DAYS" ]]; then
        local new_l2
        new_l2=$(count_new_files_since "$GROWTH_DIR/L2-reviews" "$GROWTH_DIR/L3-architecture")
        if [[ "$new_l2" -ge 1 ]]; then
            log "Cascade: L3 triggered (days since L3: $days_l3)"
            run_l3
        fi
    fi

    # L3 → L-1
    local days_l_neg1
    days_l_neg1=$(days_since_latest "$GROWTH_DIR/L-1-meta")
    if [[ "$days_l_neg1" -ge "$L_NEG1_TRIGGER_DAYS" ]]; then
        local total_growth_files
        total_growth_files=$(find "$GROWTH_DIR" -name '*.md' -type f 2>/dev/null | wc -l | tr -d ' ')
        if [[ "$total_growth_files" -ge 10 ]]; then
            log "Cascade: L-1 triggered (days since L-1: $days_l_neg1, total files: $total_growth_files)"
            run_l_neg1
        fi
    fi

    log "Cascade check done."
}

# === Status: 查看各层状态 ===

show_status() {
    echo "=========================================="
    echo "  Growth Engine Status — $(today)"
    echo "=========================================="
    echo ""

    local total_sessions=0
    local digested_count=0

    # 统计 session 总数
    for agent_dir in "$AGENTS_DIR"/*/sessions/; do
        [[ -d "$agent_dir" ]] || continue
        local c
        c=$(find "$agent_dir" -name '*.jsonl' -not -name '*.deleted' -type f 2>/dev/null | wc -l | tr -d ' ')
        total_sessions=$((total_sessions + c))
    done
    digested_count=$(wc -l < "$DIGESTED_FILE" 2>/dev/null | tr -d ' ' || echo 0)

    echo "Sessions: $digested_count / $total_sessions digested"
    echo ""

    # 各层统计
    for level in L0-digests L1-patterns L2-reviews L3-architecture L-1-meta; do
        local dir="$GROWTH_DIR/$level"
        local count
        count=$(find "$dir" -name '*.md' -type f 2>/dev/null | wc -l | tr -d ' ')
        local latest
        latest=$(find "$dir" -name '*.md' -type f -print0 2>/dev/null | xargs -0 ls -t 2>/dev/null | head -1)
        local latest_date="never"
        if [[ -n "$latest" ]]; then
            latest_date=$(stat -f '%Sm' -t '%Y-%m-%d %H:%M' "$latest" 2>/dev/null || \
                         stat -c '%y' "$latest" 2>/dev/null | cut -d. -f1)
        fi
        printf "  %-18s %3d files   last: %s\n" "$level" "$count" "$latest_date"
    done

    echo ""

    # Actions
    local action_count
    action_count=$(find "$GROWTH_DIR/actions" -name '*.md' -type f 2>/dev/null | wc -l | tr -d ' ')
    echo "Actions: $action_count recorded"
    echo ""

    # 级联状态
    echo "Cascade triggers:"
    local new_l0
    new_l0=$(count_new_files_since "$GROWTH_DIR/L0-digests" "$GROWTH_DIR/L1-patterns")
    echo "  L0→L1: $new_l0 new digests (threshold: $L1_TRIGGER_COUNT)"
    local new_l1
    new_l1=$(count_new_files_since "$GROWTH_DIR/L1-patterns" "$GROWTH_DIR/L2-reviews")
    echo "  L1→L2: $new_l1 new patterns (threshold: $L2_TRIGGER_COUNT)"
    local days_l3
    days_l3=$(days_since_latest "$GROWTH_DIR/L3-architecture")
    echo "  L2→L3: $days_l3 days since last L3 (threshold: $L3_TRIGGER_DAYS)"
    local days_neg1
    days_neg1=$(days_since_latest "$GROWTH_DIR/L-1-meta")
    echo "  L3→L-1: $days_neg1 days since last L-1 (threshold: $L_NEG1_TRIGGER_DAYS)"

    echo ""
    echo "=========================================="
}

# === Main ===

main() {
    ensure_dirs

    local cmd="${1:-help}"
    shift || true

    case "$cmd" in
        L0|l0)
            if [[ $# -lt 1 ]]; then
                err "Usage: growth-engine.sh L0 <session_path>"
                exit 1
            fi
            run_l0 "$1"
            ;;
        L1|l1)
            run_l1
            ;;
        L2|l2)
            run_l2
            ;;
        L3|l3)
            run_l3
            ;;
        L-1|l-1|Lneg1|lneg1)
            run_l_neg1
            ;;
        sweep)
            local limit=0
            if [[ "${1:-}" == "--limit" && -n "${2:-}" ]]; then
                limit="$2"
            fi
            sweep "$limit"
            ;;
        cascade|check)
            check_cascade
            ;;
        status)
            show_status
            ;;
        help|--help|-h)
            echo "Usage: growth-engine.sh <command> [args]"
            echo ""
            echo "Commands:"
            echo "  L0 <session>    Digest a single session"
            echo "  L1              Run pattern synthesis"
            echo "  L2              Run optimization review"
            echo "  L3              Run architecture review"
            echo "  L-1             Run meta optimization"
            echo "  sweep [--limit N]  Scan & digest all unprocessed sessions"
            echo "  cascade         Check & trigger cascade levels"
            echo "  status          Show growth engine status"
            echo ""
            ;;
        *)
            err "Unknown command: $cmd"
            echo "Run: growth-engine.sh help"
            exit 1
            ;;
    esac
}

main "$@"
