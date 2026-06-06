#!/usr/bin/env bash
# ============================================================
# esp_monitor.sh — 暂存 + 分析 idf.py monitor 日志
#
# 自动区分 TTY/非 TTY 场景，暂存日志到文件并执行关键字分析。
# Agent 调用此脚本即可获取结构化日志结论，无需交互操作。
#
# 用法示例：
#   # 最简：自动探测串口，采样 30s，默认 filter "*:I"
#   bash esp_monitor.sh
#
#   # 指定串口和采样时长
#   bash esp_monitor.sh /dev/ttyACM0 60
#
#   # 自定义 filter + 成功判据
#   ESP_MONITOR_FILTER="MqttProtocol:V *:I" \
#   ESP_MONITOR_SUCCESS_RE="Connected to MQTT|env data uploaded" \
#   bash esp_monitor.sh
#
#   # 仅暂存不分析（agent 自行 grep）
#   ESP_MONITOR_NO_ANALYSIS=1 bash esp_monitor.sh
#
# 参数（位置参数）：
#   $1 = 串口设备          (默认: 自动探测或 /dev/ttyACM0)
#   $2 = 采样时长(秒)      (默认: 30)
#   $3 = 日志文件路径      (默认: /tmp/esp_monitor_<timestamp>.log)
#
# 环境变量：
#   ESP_MONITOR_PORT       串口设备（优先级高于 $1）
#   ESP_MONITOR_TIMEOUT    采样时长(秒)
#   ESP_MONITOR_LOGFILE    日志输出路径
#   ESP_MONITOR_FILTER     --print_filter 值 (默认: "*:I")
#   ESP_MONITOR_SUCCESS_RE 成功判据正则（扩展内置模式）
#   ESP_MONITOR_NO_ANALYSIS 设为1跳过自动分析，仅暂存
#
# 返回码：0=成功（含分析结果），1=脚本级错误
# ============================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

PROJ_ROOT="${ESP_PROJ_ROOT:-$(pwd)}"
while [ "$PROJ_ROOT" != "/" ]; do
    [ -f "$PROJ_ROOT/CMakeLists.txt" ] || [ -f "$PROJ_ROOT/build/project_description.json" ] && break
    PROJ_ROOT=$(dirname "$PROJ_ROOT")
done
_SKILL_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

log_info()  { echo -e "${CYAN}[ESP-MONITOR]${NC} $*"; }
log_ok()    { echo -e "${GREEN}[ESP-MONITOR] ✓${NC} $*"; }
log_warn()  { echo -e "${YELLOW}[ESP-MONITOR] ⚠${NC} $*"; }
log_error() { echo -e "${RED}[ESP-MONITOR] ✗${NC} $*"; }

# ── source IDF 环境 ─────────────────────────────────────────────
# shellcheck disable=SC1091
source "${_SKILL_SCRIPT_DIR}/esp_env_setup.sh"
if command -v idf.py &>/dev/null; then
    :
elif esp_idf_try_source_export; then
    log_ok "已自动加载 ESP-IDF"
else
    log_error "无法加载 ESP-IDF 环境。请先执行: source /path/to/esp-idf/export.sh"
    log_error "或设置: export IDF_PATH=/path/to/esp-idf"
    exit 1
fi

# ── 参数解析 ────────────────────────────────────────────────────

MONITOR_PORT="${ESP_MONITOR_PORT:-${1:-}}"
MONITOR_TIMEOUT="${ESP_MONITOR_TIMEOUT:-${2:-30}}"
LOGFILE="${ESP_MONITOR_LOGFILE:-${3:-/tmp/esp_monitor_$(date +%s).log}}"
PRINT_FILTER="${ESP_MONITOR_FILTER:-*:I}"
NO_ANALYSIS="${ESP_MONITOR_NO_ANALYSIS:-0}"

# 若未指定端口，尝试从 esp_port_detect.sh 获取
if [ -z "$MONITOR_PORT" ]; then
    DETECT_OUTPUT=$(bash "${_SKILL_SCRIPT_DIR}/esp_port_detect.sh" 2>&1 || true)
    MONITOR_PORT=$(echo "$DETECT_OUTPUT" | grep '^DETECTED_PORT=' | cut -d= -f2 || true)
    if [ -z "$MONITOR_PORT" ]; then
        log_warn "未自动探测到串口，回退到 /dev/ttyACM0"
        MONITOR_PORT="/dev/ttyACM0"
    fi
fi

# 检查串口存在性
if [ ! -e "$MONITOR_PORT" ]; then
    log_error "串口 $MONITOR_PORT 不存在"
    log_error "可用串口: $(ls /dev/ttyACM* /dev/ttyUSB* 2>/dev/null || echo '无')"
    exit 1
fi

# ── 显示执行计划 ────────────────────────────────────────────────

echo ""
log_info "=========================================="
log_info "Monitor 日志暂存计划"
echo ""
echo "  串口:       $MONITOR_PORT"
echo "  采样时长:   ${MONITOR_TIMEOUT}s"
echo "  日志级别:   ${PRINT_FILTER}"
echo "  输出文件:   $LOGFILE"
echo "  自动分析:   $([ "$NO_ANALYSIS" = "1" ] && echo '否（仅暂存）' || echo '是')"
echo ""
log_info "=========================================="

# ── Step 1: 暂存日志 ────────────────────────────────────────────

echo ""
log_info "Step 1/3: 启动 monitor 并暂存日志..."

# 判断是否有 TTY（标准输入是否为终端）
if [ -t 0 ]; then
    # 交互终端：直接重定向
    log_info "  检测到交互终端，直接启动 monitor..."
    timeout "$MONITOR_TIMEOUT" idf.py -p "$MONITOR_PORT" monitor --print_filter "$PRINT_FILTER" \
        > "$LOGFILE" 2>&1 || true
else
    # 非 TTY（脚本/Agent）：用 script 分配伪终端
    # 关键：timeout 必须放在 script -c 内部，让 script 自然退出而非被强杀——
    # 被 SIGTERM 打断时 script 的 stdout pipe 缓冲区来不及 flush，导致日志几乎为空。
    # typescript 直接写到 $LOGFILE（而非 /dev/null），写完后再 strip 控制字符。
    # 必须在 script -c 内部 source IDF export.sh，否则 idf.py 不在子 shell PATH 中。
    log_info "  检测到非 TTY 环境，使用 script 分配伪终端..."
    _IDF_EXPORT="${IDF_EXPORT_SH_USED:-}"
    # 如果 IDF_EXPORT_SH_USED 未设置，尝试 glob 自动发现（多版本选最新）
    if [ -z "$_IDF_EXPORT" ]; then
        for _d in "$HOME/esp/"*/esp-idf; do
            [ -f "$_d/export.sh" ] && _IDF_EXPORT="$_d/export.sh"
        done
    fi
    _SOURCE_CMD=""
    [ -n "$_IDF_EXPORT" ] && _SOURCE_CMD=". '${_IDF_EXPORT}' >/dev/null 2>&1; "
    # ESP_MONITOR_RESET=1: 在 monitor 启动前先触发 chip reset，用于设备已运行时从头抓启动日志
    _RESET_CMD=""
    if [ "${ESP_MONITOR_RESET:-0}" = "1" ]; then
        log_info "  触发设备复位（ESP_MONITOR_RESET=1）..."
        _RESET_CMD="python3 -m esptool -p $MONITOR_PORT run >/dev/null 2>&1 || true; "
    fi
    script -q -c \
        "${_SOURCE_CMD}${_RESET_CMD}timeout $MONITOR_TIMEOUT idf.py -p $MONITOR_PORT monitor --print_filter '$PRINT_FILTER' 2>&1; true" \
        "$LOGFILE" >/dev/null 2>&1 || true
    # 去除 ANSI 转义序列和 \r，使 grep/wc 工作正常
    sed -i 's/\r//g' "$LOGFILE" 2>/dev/null || true
    sed -i $'s/\033\[[0-9;]*[a-zA-Z]//g' "$LOGFILE" 2>/dev/null || true
fi

LINE_COUNT=$(wc -l < "$LOGFILE" 2>/dev/null || echo "0")
log_ok "日志已暂存: $LOGFILE (${LINE_COUNT} 行)"

if [ "$LINE_COUNT" -eq 0 ]; then
    log_error "暂存日志为空！可能原因："
    echo "  1. 串口被占用: lsof $MONITOR_PORT"
    echo "  2. 设备未运行或未连接"
    echo "  3. 波特率不匹配"
    exit 1
fi

# ── Step 2: 崩溃/异常检查 ───────────────────────────────────────

echo ""
log_info "Step 2/3: 检查崩溃/异常..."

CRASH_RE="Guru Meditation|Stack overflow|abort\(\)|LoadProhibited|StoreProhibited|Task watchdog|assert failed|rst:0x[^1]"

CRASH_FOUND=false
CRASH_LINES=$(grep -nE "$CRASH_RE" "$LOGFILE" 2>/dev/null || true)

if [ -n "$CRASH_LINES" ]; then
    CRASH_FOUND=true
    CRASH_COUNT=$(echo "$CRASH_LINES" | wc -l)
    log_error "发现 ${CRASH_COUNT} 条崩溃/异常匹配:"
    echo ""
    echo "$CRASH_LINES" | head -20 | while IFS= read -r line; do
        echo "  $line"
    done
    echo ""
else
    log_ok "无崩溃/异常迹象"
fi

# ── Step 3: 成功判据关键字分析 ─────────────────────────────────

# 通用默认值，仅匹配基础启动成功标志；务必通过 ESP_MONITOR_SUCCESS_RE 环境变量按任务覆盖
DEFAULT_SUCCESS_RE="cpu_start|app_main|main_task|esp_image"

SUCCESS_RE="${ESP_MONITOR_SUCCESS_RE:-$DEFAULT_SUCCESS_RE}"

if [ "$NO_ANALYSIS" != "1" ]; then
    echo ""
    log_info "Step 3/3: 成功判据关键字分析..."
    echo "  匹配模式: ${SUCCESS_RE}"
    echo ""

    SUCCESS_MATCHES=$(grep -nE "$SUCCESS_RE" "$LOGFILE" 2>/dev/null || true)

    if [ -n "$SUCCESS_MATCHES" ]; then
        MATCH_COUNT=$(echo "$SUCCESS_MATCHES" | wc -l)
        log_ok "找到 ${MATCH_COUNT} 条匹配记录:"
        echo ""
        echo "$SUCCESS_MATCHES" | while IFS= read -r line; do
            echo "  $line"
        done
    else
        log_warn "未找到成功判据匹配"
        echo ""
        echo "  可能原因："
        echo "  1. 功能尚未执行到（采样时间不够长）"
        echo "  2. 日志级别过滤掉了关键输出（当前 filter: ${PRINT_FILTER}）"
        echo "  3. 功能代码存在 bug 导致未输出预期日志"
        echo ""
        echo "  建议："
        echo "  1. 延长采样: ESP_MONITOR_TIMEOUT=60 bash esp_monitor.sh"
        echo "  2. 降低过滤: ESP_MONITOR_FILTER='*:D' bash esp_monitor.sh"
        echo "  3. 手动检查日志: less $LOGFILE"
    fi
fi

# ── 输出文件路径供调用方使用 ───────────────────────────────────

echo ""
log_info "=========================================="
log_info "Monitor 分析完成"
echo ""
echo "  日志文件: $LOGFILE"
echo "  日志行数: $LINE_COUNT"
if [ -n "${SUCCESS_MATCHES:-}" ]; then
    echo "  匹配成功: $(echo "$SUCCESS_MATCHES" | wc -l) 条"
fi
if $CRASH_FOUND; then
    echo "  崩溃检查: ❌ 发现问题"
else
    echo "  崩溃检查: ✓ 正常"
fi
log_info "=========================================="

# 输出可被调用方 eval 的变量
echo ""
echo "ESP_MONITOR_LOGFILE=$LOGFILE"
echo "ESP_MONITOR_PORT=$MONITOR_PORT"
echo "ESP_MONITOR_CRASH_FOUND=$CRASH_FOUND"

# 返回码：有崩溃时也返回 1（方便 CI/Agent 判断）
if $CRASH_FOUND; then
    exit 1
fi
