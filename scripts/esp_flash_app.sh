#!/usr/bin/env bash
# ============================================================
# esp_flash_app.sh — 定向烧录 App 分区（OTA-safe，日常开发用）
# 用途：仅烧录 ota_0 分区，不覆盖 bootloader/分区表/otadata
# 返回码：0=成功，1=失败
# 说明：无交互确认；依赖步骤 1 的 esp_port_detect 与上方烧录计划展示
#
# 参数（可选，未传则自动探测）：
#   $1 = 串口设备  (e.g. /dev/ttyACM0)
#   $2 = app bin 路径（可选，默认从 CMakeLists.txt 项目名 + flasher_args.json 自动推断）
#
# 用法示例：
#   bash esp_flash_app.sh
#   bash esp_flash_app.sh /dev/ttyACM1
#   bash esp_flash_app.sh /dev/ttyACM0 build/myproject.bin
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
PARTITIONS_CSV="${PROJ_ROOT}/partitions.csv"

log_info()  { echo -e "${CYAN}[ESP-FLASH]${NC} $*"; }
log_ok()    { echo -e "${GREEN}[ESP-FLASH] ✓${NC} $*"; }
log_warn()  { echo -e "${YELLOW}[ESP-FLASH] ⚠${NC} $*"; }
log_error() { echo -e "${RED}[ESP-FLASH] ✗${NC} $*"; }

# Agent / 新开 bash 调用时通常未 source export.sh；在本进程内补齐 PATH，子脚本也会各自 source
_SKILL_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${_SKILL_SCRIPT_DIR}/esp_env_setup.sh"
if command -v esptool.py &>/dev/null; then
    :
elif esp_idf_try_source_export; then
    log_ok "已自动加载 ESP-IDF（esptool.py 可用）"
else
    log_warn "未能自动加载 ESP-IDF（可设置 IDF_PATH / ESP_IDF_EXPORT_SH）；将尝试 python3 -m esptool"
fi

# ── 1. 先执行安全检查 ────────────────────────────────────────

echo ""
log_info "步骤 1/4：运行硬件安全检查..."
DETECT_OUTPUT=$(bash "${_SKILL_SCRIPT_DIR}/esp_port_detect.sh" 2>&1)
echo "$DETECT_OUTPUT"

# 解析探测到的端口和芯片
DETECTED_PORT=$(echo "$DETECT_OUTPUT" | grep '^DETECTED_PORT=' | cut -d= -f2 || true)
DETECTED_CHIP=$(echo "$DETECT_OUTPUT" | grep '^DETECTED_CHIP=' | cut -d= -f2 || true)

# ── 2. 确定参数 ──────────────────────────────────────────────

echo ""
log_info "步骤 2/4：确定烧录参数..."

# 串口：命令行参数 > 探测结果
FLASH_PORT="${1:-${DETECTED_PORT:-/dev/ttyACM0}}"
log_info "  串口: $FLASH_PORT"

# Chip
CHIP="${DETECTED_CHIP:-esp32p4}"

# 从 CMakeLists.txt 读取项目名，推断 app bin 文件名
PROJECT_NAME=$(grep -oP '(?i)project\(\s*\K[^)\s]+' "${PROJ_ROOT}/CMakeLists.txt" 2>/dev/null | head -1)
if [ -z "$PROJECT_NAME" ]; then
    log_warn "无法从 CMakeLists.txt 解析项目名，将从 flasher_args.json 或 build/ 目录探测"
fi

# 从 flasher_args.json 读取 flash 参数
FLASH_MODE="dio"
FLASH_FREQ="80m"
FLASH_SIZE="32MB"
APP_OFFSET=""
APP_BIN_REL="${PROJECT_NAME:+${PROJECT_NAME}.bin}"
BAUD="2000000"

if [ -f "$FLASHER_ARGS" ]; then
    _mode=$(python3 -c "
import json
d = json.load(open('$FLASHER_ARGS'))
args = d.get('write_flash_args', [])
try: print(args[args.index('--flash_mode')+1])
except: print('')
" 2>/dev/null)
    _freq=$(python3 -c "
import json
d = json.load(open('$FLASHER_ARGS'))
args = d.get('write_flash_args', [])
try: print(args[args.index('--flash_freq')+1])
except: print('')
" 2>/dev/null)
    _size=$(python3 -c "
import json
d = json.load(open('$FLASHER_ARGS'))
args = d.get('write_flash_args', [])
try: print(args[args.index('--flash_size')+1])
except: print('')
" 2>/dev/null)
    # 从 flash_files 找 app bin：排除 bootloader/partition-table/otadata，取最大偏移的 .bin
    _offset_and_bin=$(python3 -c "
import json, os
proj = '$PROJECT_NAME'
d = json.load(open('$FLASHER_ARGS'))
ff = d.get('flash_files', {})
skip = {'bootloader', 'partition-table', 'partition_table', 'otadata', 'phy_init'}
candidates = []
for addr, f in ff.items():
    fname = os.path.basename(f)
    if not f.endswith('.bin'):
        continue
    if any(s in f for s in skip):
        continue
    # 优先匹配项目名
    if proj and fname == proj + '.bin':
        print(addr + '|' + fname)
        exit()
    candidates.append((int(addr, 16), addr, fname))
if candidates:
    candidates.sort(key=lambda x: x[0], reverse=True)
    print(candidates[0][1] + '|' + candidates[0][2])
" 2>/dev/null)

    [ -n "$_mode" ]   && FLASH_MODE="$_mode"
    [ -n "$_freq" ]   && FLASH_FREQ="$_freq"
    [ -n "$_size" ]   && FLASH_SIZE="$_size"
    if [ -n "$_offset_and_bin" ]; then
        APP_OFFSET="${_offset_and_bin%%|*}"
        _detected_bin="${_offset_and_bin##*|}"
        # 仅当未通过项目名确定时才覆盖
        [ -z "$APP_BIN_REL" ] && APP_BIN_REL="$_detected_bin"
    fi

    log_ok "从 flasher_args.json 读取参数成功"
else
    log_warn "flasher_args.json 不存在，使用默认参数"
fi

# flasher_args.json 也找不到时，fallback 到 build/ 目录 glob
if [ -z "$APP_BIN_REL" ]; then
    _glob=$(ls "${PROJ_ROOT}/build/"*.bin 2>/dev/null \
        | xargs -I{} basename {} \
        | grep -v 'bootloader\|partition\|otadata\|phy_init' \
        | head -1)
    [ -n "$_glob" ] && APP_BIN_REL="$_glob" \
        && log_warn "回退：从 build/ 目录选取 ${APP_BIN_REL}"
fi

[ -z "$APP_OFFSET" ] && APP_OFFSET="0x200000" \
    && log_warn "未能从 flasher_args.json 确定偏移，使用默认 0x200000"

# 命令行参数 $2 可覆盖 bin 路径
if [ -n "${2:-}" ]; then
    APP_BIN="${2}"
else
    APP_BIN="${PROJ_ROOT}/build/${APP_BIN_REL}"
fi

# 验证 bin 文件存在
if [ ! -f "$APP_BIN" ]; then
    log_error "App bin 不存在: $APP_BIN"
    echo "  请先执行: idf.py build"
    exit 1
fi
BIN_SIZE=$(du -h "$APP_BIN" | cut -f1)
BIN_TIME=$(date -r "$APP_BIN" "+%Y-%m-%d %H:%M:%S")

# 从 partitions.csv 再次确认 app offset
if [ -f "$PARTITIONS_CSV" ]; then
    CSV_OFFSET=$(grep 'ota_0' "$PARTITIONS_CSV" 2>/dev/null | awk -F',' '{gsub(/[[:space:]]/,"",$4); print $4}' | tr -d '\r' || true)
    if [ -n "$CSV_OFFSET" ] && [ "$CSV_OFFSET" != "$APP_OFFSET" ]; then
        log_warn "partitions.csv ota_0 offset=${CSV_OFFSET}，flasher_args 为 ${APP_OFFSET}"
        log_warn "以 partitions.csv 为准，使用 ${CSV_OFFSET}"
        APP_OFFSET="$CSV_OFFSET"
    fi
fi

# ── 3. 显示烧录计划并确认 ────────────────────────────────────

echo ""
log_info "步骤 3/4：烧录计划确认"
echo ""
echo "  ┌─────────────────────────────────────────────────────────┐"
echo "  │  烧录类型：仅 App 分区（OTA-safe，不覆盖 bootloader）   │"
echo "  ├─────────────────────────────────────────────────────────┤"
printf "  │  串口:     %-44s │\n" "$FLASH_PORT"
printf "  │  芯片:     %-44s │\n" "$CHIP"
printf "  │  波特率:   %-44s │\n" "$BAUD"
printf "  │  Flash:    mode=%-4s  freq=%-5s  size=%-6s        │\n" "$FLASH_MODE" "$FLASH_FREQ" "$FLASH_SIZE"
printf "  │  偏移:     %-44s │\n" "$APP_OFFSET"
printf "  │  文件:     %-44s │\n" "$(basename $APP_BIN) (${BIN_SIZE}, ${BIN_TIME})"
echo "  └─────────────────────────────────────────────────────────┘"
echo ""

# 构建最终命令
FLASH_CMD="esptool.py -p ${FLASH_PORT} -b ${BAUD} --before default_reset --after hard_reset --chip ${CHIP} write_flash --flash_mode ${FLASH_MODE} --flash_freq ${FLASH_FREQ} --flash_size ${FLASH_SIZE} ${APP_OFFSET} ${APP_BIN}"

echo "  执行命令："
echo "  $FLASH_CMD"
echo ""

# 检查 esptool 是否可用（优先 esptool.py，其次 python3 -m esptool）
if ! command -v esptool.py &>/dev/null; then
    log_warn "esptool.py 未在 PATH，尝试 python3 -m esptool..."
    if ! python3 -m esptool version &>/dev/null 2>&1; then
        log_error "esptool 不可用。请任选其一："
        echo "  1) 设置环境后重试: export IDF_PATH=/path/to/esp-idf"
        echo "     或: export ESP_IDF_EXPORT_SH=/path/to/esp-idf/export.sh"
        echo "  2) 先运行 esp_env_setup.sh 获取 IDF 路径，再手动 source"
        exit 1
    fi
    FLASH_CMD="python3 -m esptool -p ${FLASH_PORT} -b ${BAUD} --before default_reset --after hard_reset --chip ${CHIP} write_flash --flash_mode ${FLASH_MODE} --flash_freq ${FLASH_FREQ} --flash_size ${FLASH_SIZE} ${APP_OFFSET} ${APP_BIN}"
fi

log_info "无交互确认，直接执行烧录（步骤 1 已通过 esp_port_detect 校验）"

# ── 4. 执行烧录 ──────────────────────────────────────────────

echo ""
log_info "步骤 4/4：开始烧录..."
echo ""

if $FLASH_CMD; then
    echo ""
    log_ok "烧录成功！"
    echo ""
    echo "  下一步建议："
    echo "  1. 启动监控: idf.py -p ${FLASH_PORT} monitor"
    echo "  2. 确认设备正常启动，日志无崩溃"
else
    echo ""
    log_error "烧录失败！"
    echo ""
    echo "  排查步骤："
    echo "  1. 检查串口未被占用: lsof ${FLASH_PORT}"
    echo "  2. 检查 USB 连接，尝试拔插重连"
    echo "  3. 手动进入下载模式（BOOT 键按住 + RST 键）"
    echo "  4. 尝试降低波特率: 修改脚本 BAUD=460800"
    exit 1
fi
