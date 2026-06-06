#!/usr/bin/env bash
# ============================================================
# esp_env_setup.sh — ESP-IDF 环境探测、初始化、工具链检查
#
# 双模式：
#   直接执行  → 诊断报告，末行输出 ESP_IDF_PATH_DETECTED=<path>
#   source   → 定义 esp_idf_try_source_export() 并自动补齐 PATH
#
# 探测优先级（热路径优先）：
#   1. build/project_description.json → idf_path 字段（零扫描）
#   2. build/config.env → IDF_PATH 字段
#   3. $IDF_PATH 环境变量
#   4. 全局搜索 idf.py → 多版本时提示用户选择 → 保存到 memory → 首次 build
#   5. 固定路径回退
#
# 返回码：0=成功，1=失败
# ============================================================

# ── 判断是否被 source ───────────────────────────────────────────
_ESP_SETUP_IS_SOURCED=false
[[ "${BASH_SOURCE[0]}" != "${0}" ]] && _ESP_SETUP_IS_SOURCED=true

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

PROJ_ROOT="${ESP_PROJ_ROOT:-$(pwd)}"
# Walk up from PROJ_ROOT to find the real IDF project root if needed
while [ "$PROJ_ROOT" != "/" ]; do
    if [ -f "$PROJ_ROOT/CMakeLists.txt" ] || [ -f "$PROJ_ROOT/build/project_description.json" ]; then
        break
    fi
    PROJ_ROOT=$(dirname "$PROJ_ROOT")
done

log_info()  { echo -e "${CYAN}[ESP-ENV]${NC} $*"; }
log_ok()    { echo -e "${GREEN}[ESP-ENV] ✓${NC} $*"; }
log_warn()  { echo -e "${YELLOW}[ESP-ENV] ⚠${NC} $*"; }
log_error() { echo -e "${RED}[ESP-ENV] ✗${NC} $*"; }

# ── 核心：IDF 路径发现（唯一入口） ──────────────────────────────

discover_idf_path() {
    local _idf=""
    local _source=""

    # ── 优先级 1：build/project_description.json（热路径） ──
    if [ -f "${PROJ_ROOT}/build/project_description.json" ]; then
        _idf=$(python3 -c "
import json
try:
    d = json.load(open('${PROJ_ROOT}/build/project_description.json'))
    print(d.get('idf_path', ''))
except: print('')
" 2>/dev/null)
        if [ -n "$_idf" ] && [ -d "$_idf" ] && [ -f "$_idf/export.sh" ]; then
            echo "$_idf"
            echo "build/project_description.json"
            return 0
        fi
    fi

    # ── 优先级 2：build/config.env（替代热路径，文件更小） ──
    if [ -f "${PROJ_ROOT}/build/config.env" ]; then
        _idf=$(python3 -c "
import json
try:
    d = json.load(open('${PROJ_ROOT}/build/config.env'))
    print(d.get('IDF_PATH', ''))
except: print('')
" 2>/dev/null)
        if [ -n "$_idf" ] && [ -d "$_idf" ] && [ -f "$_idf/export.sh" ]; then
            echo "$_idf"
            echo "build/config.env"
            return 0
        fi
    fi

    # ── 优先级 3：$IDF_PATH 环境变量 ──
    if [ -n "${IDF_PATH:-}" ] && [ -d "$IDF_PATH" ] && [ -f "${IDF_PATH}/export.sh" ]; then
        echo "$IDF_PATH"
        echo "\$IDF_PATH"
        return 0
    fi

    # ── 优先级 4：全局搜索 idf.py（冷启动） ──
    local _candidates=()
    # 4a: PATH 中的 idf.py
    if _which_idf=$(command -v idf.py 2>/dev/null); then
        _idf=$(dirname "$(dirname "$(readlink -f "$_which_idf")")" 2>/dev/null)
        if [ -n "$_idf" ] && [ -f "$_idf/export.sh" ]; then
            _candidates+=("$_idf")
        fi
    fi
    # 4b: 常用安装目录
    local _search_dirs=(
        "$HOME/esp"
        "$HOME/espressif"
        "$HOME/.espressif"
        "/opt"
        "/usr/local"
    )
    for _base in "${_search_dirs[@]}"; do
        if [ -d "$_base" ]; then
            while IFS= read -r -d '' _d; do
                if [ -f "$_d/export.sh" ]; then
                    local _already=false
                    for _c in "${_candidates[@]}"; do
                        [ "$_c" = "$_d" ] && _already=true && break
                    done
                    $_already || _candidates+=("$_d")
                fi
            done < <(find "$_base" -maxdepth 5 -type f -name "export.sh" -path "*/esp-idf/export.sh" -printf '%h\0' 2>/dev/null || true)
        fi
    done

    if [ ${#_candidates[@]} -gt 0 ]; then
        if [ ${#_candidates[@]} -eq 1 ]; then
            echo "${_candidates[0]}"
            echo "idf.py 全局搜索 (唯一)"
            return 0
        fi
        # 多版本：检查 memory 偏好
        local _memory_file="$HOME/.claude/projects/-home-hlei-aipi--ip/memory/esp_idf_preference.md"
        if [ -f "$_memory_file" ]; then
            local _preferred
            _preferred=$(grep -oP '/[^ )]+' "$_memory_file" 2>/dev/null | head -1)
            if [ -n "$_preferred" ] && [ -d "$_preferred" ] && [ -f "$_preferred/export.sh" ]; then
                echo "$_preferred"
                echo "memory 偏好"
                return 0
            fi
        fi
        # 无偏好 → 输出候选列表供调用者（agent）处理
        echo "__MULTI__"
        for _c in "${_candidates[@]}"; do
            local _ver=""
            [ -f "$_c/version.txt" ] && _ver=$(tr -d '\n' < "$_c/version.txt" 2>/dev/null)
            echo "$_c|$_ver"
        done
        return 2  # 特殊返回码：多版本需要用户选择
    fi

    # ── 优先级 5：固定路径回退 ──
    local _fallbacks=(
        "$HOME/esp/esp-idf"
        "/opt/esp-idf"
        "/usr/local/esp-idf"
        "$HOME/.espressif/esp-idf"
    )
    for _p in "${_fallbacks[@]}"; do
        if [ -d "$_p" ] && [ -f "$_p/export.sh" ]; then
            echo "$_p"
            echo "固定路径: $_p"
            return 0
        fi
    done

    return 1
}

# ── 导出函数（供其他脚本 source 后调用） ───────────────────────

esp_idf_try_source_export() {
    if command -v esptool.py &>/dev/null; then
        return 0
    fi

    local _result
    _result=$(discover_idf_path)
    local _rc=$?
    local _idf_path
    _idf_path=$(echo "$_result" | head -1)

    if [ $_rc -ne 0 ] || [ -z "$_idf_path" ]; then
        return 1
    fi

    if [ ! -f "${_idf_path}/export.sh" ]; then
        return 1
    fi

    # shellcheck disable=SC1090
    if ! source "${_idf_path}/export.sh" >/dev/null; then
        return 1
    fi

    export IDF_EXPORT_SH_USED="${_idf_path}/export.sh"
    command -v esptool.py &>/dev/null
}

# ── 保存用户选择的 IDF 版本到 memory ───────────────────────────

save_idf_preference() {
    local _idf_path="$1"
    local _version="${2:-}"
    local _memory_dir="$HOME/.claude/projects/-home-hlei-aipi--ip/memory"
    local _memory_file="$_memory_dir/esp_idf_preference.md"

    mkdir -p "$_memory_dir"
    cat > "$_memory_file" << EOF
- [IDF preferred version](esp_idf_preference.md) — $_idf_path (version: ${_version:-unknown})
EOF
}

# ═══════════════════════════════════════════════════════════════
# 被 source 的分支：定义函数 + 自动补齐
# ═══════════════════════════════════════════════════════════════

if $_ESP_SETUP_IS_SOURCED; then
    if command -v esptool.py &>/dev/null; then
        return 0 2>/dev/null || true
    fi
    esp_idf_try_source_export >/dev/null 2>&1 || true
    return 0 2>/dev/null || true
fi

# ═══════════════════════════════════════════════════════════════
# 直接执行的分支：完整诊断报告
# ═══════════════════════════════════════════════════════════════

# ── 0. 前置依赖检查 ────────────────────────────────────────────

if ! command -v python3 &>/dev/null; then
    log_error "python3 未安装或不在 PATH，无法解析 JSON 配置"
    echo "  请安装 python3: sudo apt-get install python3"
    exit 1
fi

# ── 1. 探测 IDF 路径 ──────────────────────────────────────────

echo ""
log_info "ESP-IDF 路径探测..."

_RAW=$(discover_idf_path)
_RC=$?

if [ $_RC -eq 2 ]; then
    # 多版本：提示用户选择
    log_warn "检测到多个 ESP-IDF 版本："
    echo ""
    local _idx=1
    local _lines=()
    while IFS= read -r _line; do
        [[ "$_line" == "__MULTI__" ]] && continue
        _lines+=("$_line")
        local _path="${_line%%|*}"
        local _ver="${_line#*|}"
        echo "  $_idx) $_path  (${_ver:-unknown})"
        ((_idx++))
    done <<< "$_RAW"

    echo ""
    echo "  请设置环境变量 ESP_IDF_CHOICE=<编号> 后重新运行，例如："
    echo "  export ESP_IDF_CHOICE=1 && bash $0"
    echo ""
    log_info "探测到 ${#_lines[@]} 个版本，等待用户选择..."

    # 检查是否已通过环境变量传入选择
    if [ -n "${ESP_IDF_CHOICE:-}" ]; then
        local _chosen_idx=$((ESP_IDF_CHOICE - 1))
        if [ $_chosen_idx -ge 0 ] && [ $_chosen_idx -lt ${#_lines[@]} ]; then
            local _chosen_line="${_lines[$_chosen_idx]}"
            IDF_PATH_DETECTED="${_chosen_line%%|*}"
            IDF_SOURCE="用户选择 (第 ${ESP_IDF_CHOICE} 项)"
            local _chosen_ver="${_chosen_line#*|}"
            save_idf_preference "$IDF_PATH_DETECTED" "$_chosen_ver"
            log_ok "已选择: $IDF_PATH_DETECTED"
        else
            log_error "ESP_IDF_CHOICE=${ESP_IDF_CHOICE} 超出范围 (1-${#_lines[@]})"
            exit 1
        fi
    else
        # 没有选择 → 退出让 agent 处理交互
        exit 2
    fi
elif [ $_RC -eq 0 ]; then
    IDF_PATH_DETECTED=$(echo "$_RAW" | head -1)
    IDF_SOURCE=$(echo "$_RAW" | tail -1)
else
    log_error "无法找到 ESP-IDF 安装路径！"
    echo ""
    echo "  请执行以下任一操作："
    echo "  1. 设置环境变量: export IDF_PATH=/path/to/esp-idf"
    echo "  2. 安装 ESP-IDF 到 ~/esp/<version>/esp-idf"
    exit 1
fi

log_info "ESP-IDF 路径探测结果:"
echo "  来源: ${IDF_SOURCE}"
echo "  路径: ${IDF_PATH_DETECTED}"

# 检查 export.sh 存在
if [ ! -f "${IDF_PATH_DETECTED}/export.sh" ]; then
    log_error "export.sh 不存在于 ${IDF_PATH_DETECTED}，IDF 安装可能损坏"
    exit 1
fi
log_ok "export.sh 存在，路径有效"

# 读取 IDF 版本
IDF_VERSION=""
if [ -f "${IDF_PATH_DETECTED}/version.txt" ]; then
    IDF_VERSION=$(tr -d '\n' < "${IDF_PATH_DETECTED}/version.txt")
fi
[ -n "$IDF_VERSION" ] && echo "  版本信息: $IDF_VERSION"

# ── 2. 工具链可用性检查 ────────────────────────────────────────

echo ""
log_info "工具链可用性检查..."

_TOOLCHAIN_OK=true
if [ -f "${IDF_PATH_DETECTED}/export.sh" ]; then
    if ! bash -c "
        set -e
        source '${IDF_PATH_DETECTED}/export.sh' >/dev/null 2>&1
        command -v esptool.py >/dev/null 2>&1 || exit 1
    "; then
        _TOOLCHAIN_OK=false
        log_warn "工具链未完全就绪（esptool.py 不可用）"
        log_warn "请检查 ESP-IDF 安装: cd ${IDF_PATH_DETECTED} && ./install.sh"
    else
        log_ok "工具链就绪 (esptool.py)"
    fi
fi

# ── 3. build/ 不存在时 → 触发首次构建 ─────────────────────────

if [ ! -f "${PROJ_ROOT}/build/project_description.json" ]; then
    echo ""
    log_warn "build/project_description.json 不存在，需要首次构建来生成热路径缓存"
    log_info "执行 idf.py build..."
    if bash -c "
        set -e
        source '${IDF_PATH_DETECTED}/export.sh' >/dev/null 2>&1
        cd '${PROJ_ROOT}'
        idf.py build
    "; then
        log_ok "首次构建完成，热路径缓存已就绪"
    else
        log_error "首次构建失败，请检查项目配置"
        exit 1
    fi
fi

# ── 4. 输出初始化命令 ──────────────────────────────────────────

echo ""
log_info "=========================================="
log_info "请在当前 shell 执行以下命令初始化环境："
echo ""
echo "  source ${IDF_PATH_DETECTED}/export.sh"
echo ""
log_info "=========================================="

# 末行输出供调用脚本 eval
echo "ESP_IDF_PATH_DETECTED=${IDF_PATH_DETECTED}"
echo "ESP_IDF_SOURCE=${IDF_SOURCE}"
