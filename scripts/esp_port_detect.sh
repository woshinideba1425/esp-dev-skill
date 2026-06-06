#!/usr/bin/env bash
# ============================================================
# esp_port_detect.sh — 串口自动探测与安全检查
# 用途：flash/monitor 前确认串口可用性，防止误操作
# 返回码：0=成功可继续，1=发现问题需人工确认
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
VSCODE_SETTINGS="${PROJ_ROOT}/.vscode/settings.json"
FLASHER_ARGS="${PROJ_ROOT}/build/flasher_args.json"

log_info()  { echo -e "${CYAN}[ESP-PORT]${NC} $*"; }
log_ok()    { echo -e "${GREEN}[ESP-PORT] ✓${NC} $*"; }
log_warn()  { echo -e "${YELLOW}[ESP-PORT] ⚠${NC} $*"; }
log_error() { echo -e "${RED}[ESP-PORT] ✗${NC} $*"; }

_SKILL_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${_SKILL_SCRIPT_DIR}/esp_env_setup.sh"
if ! command -v esptool.py &>/dev/null && ! esp_idf_try_source_export; then
    log_warn "未能自动加载 ESP-IDF；esptool 芯片探测可能失败（可设置 IDF_PATH 或 ESP_IDF_EXPORT_SH）"
fi

ISSUES=0

# 将芯片名规范为可比较形式（如 ESP32-P4 / esp32p4 -> esp32p4）
normalize_chip() {
    local s="${1:-}"
    python3 -c "import re,sys; print(re.sub(r'[^a-z0-9]', '', sys.argv[1].lower()))" "$s" 2>/dev/null || echo ""
}

# ── 1. 探测可用串口 ──────────────────────────────────────────

echo ""
log_info "扫描可用串口设备..."

PORTS_ACM=($(ls /dev/ttyACM* 2>/dev/null || true))
PORTS_USB=($(ls /dev/ttyUSB* 2>/dev/null || true))
ALL_PORTS=("${PORTS_ACM[@]:-}" "${PORTS_USB[@]:-}")

if [ ${#ALL_PORTS[@]} -eq 0 ] || [ -z "${ALL_PORTS[0]:-}" ]; then
    log_error "未发现任何串口设备（/dev/ttyACM* 和 /dev/ttyUSB* 均不存在）"
    echo ""
    echo "  排查建议："
    echo "  1. 检查 USB 线是否连接（数据线非充电线）"
    echo "  2. 检查驱动: lsmod | grep -E 'cdc_acm|ch341|cp210x'"
    echo "  3. 检查用户权限: groups \$(whoami) | grep dialout"
    echo "     如不在 dialout 组: sudo usermod -aG dialout \$(whoami) && 重新登录"
    exit 1
fi

echo ""
echo "  发现串口设备:"
for p in "${ALL_PORTS[@]}"; do
    [ -z "$p" ] && continue
    echo "    - $p"
done

# ── 2. 读取 .vscode/settings.json 中配置的端口 ──────────────

CONFIGURED_PORT=""
if [ -f "$VSCODE_SETTINGS" ]; then
    CONFIGURED_PORT=$(python3 -c "
import json
try:
    d = json.load(open('$VSCODE_SETTINGS'))
    print(d.get('idf.port', ''))
except:
    print('')
" 2>/dev/null)
fi

echo ""
log_info "配置端口: ${CONFIGURED_PORT:-未配置（将使用探测到的第一个端口）}"

# 确定最终使用的端口
FINAL_PORT=""
if [ -n "$CONFIGURED_PORT" ] && [ -e "$CONFIGURED_PORT" ]; then
    FINAL_PORT="$CONFIGURED_PORT"
    log_ok "使用配置端口: $FINAL_PORT"
elif [ -n "$CONFIGURED_PORT" ] && [ ! -e "$CONFIGURED_PORT" ]; then
    log_warn "配置端口 ${CONFIGURED_PORT} 不存在，回退到探测到的端口"
    for p in "${ALL_PORTS[@]}"; do
        [ -z "$p" ] && continue
        FINAL_PORT="$p"
        break
    done
else
    # 未配置，使用探测到的第一个
    for p in "${ALL_PORTS[@]}"; do
        [ -z "$p" ] && continue
        FINAL_PORT="$p"
        break
    done
fi

if [ -z "$FINAL_PORT" ]; then
    log_error "无法确定有效串口"
    exit 1
fi

# ── 3. 检查串口是否被占用 ────────────────────────────────────

echo ""
log_info "检查串口占用状态: $FINAL_PORT"

BUSY_PROCS=$(lsof "$FINAL_PORT" 2>/dev/null | tail -n +2 || true)
if [ -n "$BUSY_PROCS" ]; then
    log_warn "串口 ${FINAL_PORT} 当前被占用！"
    echo ""
    echo "  占用进程："
    echo "$BUSY_PROCS" | while IFS= read -r line; do
        echo "    $line"
    done
    echo ""
    echo "  处理建议（任选一）："
    echo "  a) 在终端中按 Ctrl+] 退出 idf.py monitor"
    echo "  b) 找到 PID 后执行: kill -9 <PID>"
    # 提取 PID 方便用户直接复制
    PIDS=$(lsof "$FINAL_PORT" 2>/dev/null | tail -n +2 | awk '{print $2}' | sort -u || true)
    if [ -n "$PIDS" ]; then
        echo "  c) 直接执行: kill -9 $(echo $PIDS | tr '\n' ' ')"
    fi
    ISSUES=$((ISSUES + 1))
else
    log_ok "串口 ${FINAL_PORT} 空闲，可用"
fi

# ── 4. 芯片三方一致性：期望值 / 构建产物 / 串口硬件 ───────────

echo ""
log_info "芯片三方一致性检查（EXPECTED / flasher_args.json / esptool 硬件）..."

EXPECTED_CHIP=$(awk -F= '/^CONFIG_IDF_TARGET=/{gsub(/"/,"",$2); gsub(/[[:space:]]/,"",$2); print $2}' "${PROJ_ROOT}/sdkconfig.defaults" 2>/dev/null)
[ -z "$EXPECTED_CHIP" ] && EXPECTED_CHIP="esp32p4"  # fallback 若 sdkconfig.defaults 未声明
EXPECTED_NORM=$(normalize_chip "$EXPECTED_CHIP")

FLASHER_CHIP=""
if [ -f "$FLASHER_ARGS" ]; then
    FLASHER_CHIP=$(python3 -c "
import json
try:
    d = json.load(open('$FLASHER_ARGS'))
    print(d.get('extra_esptool_args', {}).get('chip', ''))
except Exception:
    print('')
" 2>/dev/null)
fi
FLASHER_NORM=$(normalize_chip "$FLASHER_CHIP")

echo "  期望芯片 (脚本):     ${EXPECTED_CHIP}  (norm=${EXPECTED_NORM})"
echo "  flasher_args chip:   ${FLASHER_CHIP:-（无）}  (norm=${FLASHER_NORM:-空})"

# 串口硬件：esptool.py chip_id
ESPTOOL_LOG=$(mktemp)
trap 'rm -f "$ESPTOOL_LOG"' EXIT

log_info "正在通过 esptool.py 读取串口 ${FINAL_PORT} 上的芯片型号..."
set +e
esptool.py -p "$FINAL_PORT" chip_id >"$ESPTOOL_LOG" 2>&1
ESPTOOL_RC=$?
set -e

ACTUAL_RAW=$(python3 -c "
import re, sys
try:
    text = open(sys.argv[1], encoding='utf-8', errors='ignore').read()
except OSError:
    print('')
    raise SystemExit(0)
m = re.search(r'^Chip is\s+([A-Za-z0-9_-]+)', text, re.M)
if not m:
    m = re.search(r'Detecting chip type\.*\s*([A-Za-z0-9_-]+)', text)
print(m.group(1) if m else '')
" "$ESPTOOL_LOG" 2>/dev/null)

ACTUAL_NORM=$(python3 -c "
import re, sys
try:
    text = open(sys.argv[1], encoding='utf-8', errors='ignore').read()
except OSError:
    print('')
    raise SystemExit(0)
m = re.search(r'^Chip is\s+([A-Za-z0-9_-]+)', text, re.M)
if not m:
    m = re.search(r'Detecting chip type\.*\s*([A-Za-z0-9_-]+)', text)
chip = m.group(1) if m else ''
print(re.sub(r'[^a-z0-9]', '', chip.lower()))
" "$ESPTOOL_LOG" 2>/dev/null)

echo "  串口探测 (esptool):  ${ACTUAL_RAW:-（未解析）}  (norm=${ACTUAL_NORM:-空})  rc=${ESPTOOL_RC}"

if [ "$ESPTOOL_RC" -ne 0 ] || [ -z "$ACTUAL_NORM" ]; then
    log_error "esptool 无法从 ${FINAL_PORT} 读取芯片（退出码 ${ESPTOOL_RC}）。"
    echo "  可能原因：串口被占用、无权限、设备未连接或未进入下载模式。"
    echo "  esptool 最近输出："
    tail -n 25 "$ESPTOOL_LOG" 2>/dev/null | sed 's/^/    /' || true
    ISSUES=$((ISSUES + 1))
else
    log_ok "硬件芯片识别成功: ${ACTUAL_RAW:-?}"
fi

# 三方 norm 比对（硬件成功时才与 EXPECTED 比）
if [ -n "$ACTUAL_NORM" ] && [ "$ACTUAL_NORM" != "$EXPECTED_NORM" ]; then
    log_error "串口上的芯片 (${ACTUAL_RAW:-?} -> ${ACTUAL_NORM}) 与脚本期望 ${EXPECTED_CHIP} (${EXPECTED_NORM}) 不一致！"
    echo "  → 请确认接的是目标板，或修改脚本中的 EXPECTED_CHIP。"
    ISSUES=$((ISSUES + 1))
elif [ -n "$ACTUAL_NORM" ]; then
    log_ok "硬件芯片与 EXPECTED_CHIP 一致 ✓"
fi

if [ ! -f "$FLASHER_ARGS" ]; then
    log_warn "build/flasher_args.json 不存在，请先执行 idf.py build"
    ISSUES=$((ISSUES + 1))
elif [ -z "$FLASHER_CHIP" ]; then
    log_warn "flasher_args.json 中未找到 extra_esptool_args.chip"
    ISSUES=$((ISSUES + 1))
else
    if [ -n "$FLASHER_NORM" ] && [ "$FLASHER_NORM" != "$EXPECTED_NORM" ]; then
        log_error "flasher_args.json 中 chip=${FLASHER_CHIP} (${FLASHER_NORM}) 与期望 ${EXPECTED_CHIP} (${EXPECTED_NORM}) 不符！"
        echo "  → 请重新执行: idf.py set-target esp32p4 && idf.py build"
        ISSUES=$((ISSUES + 1))
    elif [ -n "$FLASHER_NORM" ]; then
        log_ok "flasher_args.json chip 与 EXPECTED_CHIP 一致 ✓"
    fi
    if [ -n "$ACTUAL_NORM" ] && [ -n "$FLASHER_NORM" ] && [ "$ACTUAL_NORM" != "$FLASHER_NORM" ]; then
        log_error "硬件芯片 (${ACTUAL_NORM}) 与构建产物 flasher_args (${FLASHER_NORM}) 不一致！勿在此设备上烧录当前 build。"
        ISSUES=$((ISSUES + 1))
    elif [ -n "$ACTUAL_NORM" ] && [ -n "$FLASHER_NORM" ]; then
        log_ok "硬件芯片与 flasher_args.json 一致 ✓"
    fi
fi

trap - EXIT
rm -f "$ESPTOOL_LOG"

# ── 5. 检查 app bin 存在 ─────────────────────────────────────

echo ""
log_info "检查构建产物..."

# 从 CMakeLists.txt 读取项目名
PROJECT_NAME=$(grep -oP '(?i)project\(\s*\K[^)\s]+' "${PROJ_ROOT}/CMakeLists.txt" 2>/dev/null | head -1)
if [ -z "$PROJECT_NAME" ]; then
    PROJECT_NAME="Laminate_V2"  # fallback
fi

APP_BIN="${PROJ_ROOT}/build/${PROJECT_NAME}.bin"
APP_BIN_FOUND=false
if [ -f "$APP_BIN" ]; then
    APP_BIN_FOUND=true
else
    # fallback: glob build/ 下排除 bootloader/partition/otadata 的第一个 .bin
    _fallback_bin=$(ls "${PROJ_ROOT}/build/"*.bin 2>/dev/null | grep -v 'bootloader\|partition\|otadata\|phy_init' | head -1)
    if [ -n "$_fallback_bin" ]; then
        APP_BIN="$_fallback_bin"
        APP_BIN_FOUND=true
    fi
fi

if $APP_BIN_FOUND; then
    BIN_SIZE=$(du -h "$APP_BIN" | cut -f1)
    BIN_TIME=$(date -r "$APP_BIN" "+%Y-%m-%d %H:%M:%S")
    log_ok "app bin 存在: $(basename "$APP_BIN") (${BIN_SIZE}, ${BIN_TIME})"
else
    log_warn "build/${PROJECT_NAME}.bin 不存在，请先执行 idf.py build"
    ISSUES=$((ISSUES + 1))
fi

# ── 6. 汇总结果 ──────────────────────────────────────────────

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
if [ $ISSUES -eq 0 ]; then
    log_ok "所有检查通过，可以继续烧录/监控"
    echo ""
    echo "  最终使用端口: $FINAL_PORT"
    if [ -n "$ACTUAL_RAW" ]; then
        echo "  目标芯片:     $EXPECTED_CHIP（硬件确认: ${ACTUAL_RAW}）"
    else
        echo "  目标芯片:     $EXPECTED_CHIP"
    fi
    echo "  烧录命令参考:"
    echo "    esptool.py -p $FINAL_PORT -b 2000000 --before default_reset \\"
    echo "      --after hard_reset --chip $EXPECTED_CHIP write_flash \\"
    echo "      --flash_mode dio --flash_freq 80m --flash_size 32MB \\"
    echo "      0x200000 build/Laminate_V2.bin"
else
    log_error "发现 ${ISSUES} 个问题，必须解决后再继续操作！"
    echo ""
    echo "  ⚠️  危险操作已停止，请人工检查上述问题后重新运行此脚本"
    exit 1
fi

# 导出变量供调用方使用
echo ""
CHIP_EXPORT="$EXPECTED_CHIP"
if [ -n "$ACTUAL_NORM" ]; then
    CHIP_EXPORT="$ACTUAL_NORM"
fi
echo "DETECTED_PORT=$FINAL_PORT"
echo "DETECTED_CHIP=$CHIP_EXPORT"
