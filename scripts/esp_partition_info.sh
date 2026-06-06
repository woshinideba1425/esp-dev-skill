#!/usr/bin/env bash
# ============================================================
# esp_partition_info.sh — 解析并展示项目分区信息
# 用途：在烧录前了解分区布局，辅助决定烧录策略
# ============================================================

set -euo pipefail

CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

PROJ_ROOT="${ESP_PROJ_ROOT:-$(pwd)}"
while [ "$PROJ_ROOT" != "/" ]; do
    [ -f "$PROJ_ROOT/CMakeLists.txt" ] || [ -f "$PROJ_ROOT/build/project_description.json" ] && break
    PROJ_ROOT=$(dirname "$PROJ_ROOT")
done

log_info() { echo -e "${CYAN}[ESP-PART]${NC} $*"; }
log_ok()   { echo -e "${GREEN}[ESP-PART] ✓${NC} $*"; }
log_warn() { echo -e "${YELLOW}[ESP-PART] ⚠${NC} $*"; }

echo ""
log_info "分区表解析（来源: partitions.csv）"
echo ""

# 1. 展示原始分区表
if [ -f "${PROJ_ROOT}/partitions.csv" ]; then
    echo "  ┌──────────────┬──────┬──────────┬──────────┬───────┐"
    echo "  │ 名称         │ 类型 │ 子类型   │ 偏移     │ 大小  │"
    echo "  ├──────────────┼──────┼──────────┼──────────┼───────┤"

    OFFSET_AUTO=0x9000   # 第一个非 bootloader 分区的默认起始地址
    while IFS=',' read -r name type subtype offset size flags; do
        # 跳过注释行和空行
        [[ "$name" =~ ^[[:space:]]*# ]] && continue
        [[ -z "${name// }" ]] && continue

        name="${name// /}"
        type="${type// /}"
        subtype="${subtype// /}"
        offset="${offset// /}"
        size="${size// /}"

        printf "  │ %-12s │ %-4s │ %-8s │ %-8s │ %-5s │\n" \
            "$name" "$type" "$subtype" "${offset:-auto}" "${size}"
    done < "${PROJ_ROOT}/partitions.csv"

    echo "  └──────────────┴──────┴──────────┴──────────┴───────┘"
else
    log_warn "partitions.csv 未找到"
fi

# 2. 从 flasher_args.json 读取实际烧录地址
echo ""
log_info "实际烧录地址（来源: build/flasher_args.json）"
echo ""

FLASHER_JSON="${PROJ_ROOT}/build/flasher_args.json"
if [ -f "$FLASHER_JSON" ]; then
    python3 - <<'PYEOF'
import json, os

proj_root = os.environ.get('PROJ_ROOT', '')
# 通过父目录计算
script_dir = os.path.dirname(os.path.abspath(__file__))
proj_root = os.path.normpath(os.path.join(script_dir, '..', '..', '..', '..'))

flasher_file = os.path.join(proj_root, 'build', 'flasher_args.json')
if not os.path.exists(flasher_file):
    print("  flasher_args.json 不存在，请先 idf.py build")
    exit(0)

d = json.load(open(flasher_file))
flash_files = d.get('flash_files', {})
app_info = d.get('app', {})
extra = d.get('extra_esptool_args', {})
write_args = d.get('write_flash_args', [])

print("  Flash 参数: " + " ".join(write_args))
print(f"  目标芯片:   {extra.get('chip', 'unknown')}")
print("")
print("  各分区烧录地址:")
for offset, fname in sorted(flash_files.items(), key=lambda x: int(x[0], 16)):
    label = ""
    if 'bootloader' in fname: label = " ← bootloader"
    elif 'partition-table' in fname: label = " ← 分区表"
    elif 'ota_data' in fname: label = " ← OTA 启动数据"
    elif app_info.get('file', '') == fname: label = " ← ★ APP (仅此项日常烧录)"
    print(f"    {offset}  {fname}{label}")

print("")
print("  OTA 策略建议:")
if app_info:
    print(f"    日常迭代: 仅烧录 {app_info.get('offset')} {app_info.get('file')}")
    print( "    首次/分区变更: 全量烧录（idf.py flash）")
PYEOF
    log_ok "分区信息读取完成"
else
    log_warn "build/flasher_args.json 不存在，请先执行 idf.py build"
fi

# 3. 判断是否有 OTA 分区
echo ""
HAS_OTA=$(grep -c 'ota_0\|ota_1' "${PROJ_ROOT}/partitions.csv" 2>/dev/null || echo "0")
if [ "$HAS_OTA" -gt "0" ]; then
    log_ok "检测到 OTA 双分区（ota_0 + ota_1）"
    echo ""
    echo "  ✅ 推荐烧录策略：仅写 ota_0 分区（0x200000），保留 bootloader 和分区表"
    echo "  命令："
    echo "    bash esp_flash_app.sh"
else
    log_warn "未检测到 OTA 分区，将使用全量烧录"
    echo "  命令: idf.py -p /dev/ttyACM0 flash"
fi
