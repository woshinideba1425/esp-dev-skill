---
name: esp-dev-skill
description: ESP-IDF 项目开发全流程规范（通用）。触发条件：当前项目为 ESP-IDF 项目（检测到 build/project_description.json 或 CMakeLists.txt 含 idf.py 引用）。涵盖环境探测→构建→烧录→日志验证完整闭环，所有脚本位于 scripts/ 目录，已集成 IDF 环境自动加载及 TTY 检测。
source: project
license: Apache-2.0
---
# ESP-IDF 项目开发全流程规范

## 快速参考（速查卡片）

| 你要做什么 | 命令 |
|-----------|------|
| 探测 IDF 环境 | `bash scripts/esp_env_setup.sh` |
| 构建 | `idf.py build`（脚本内部已自动 source export.sh） |
| 检查串口/硬件 | `bash scripts/esp_port_detect.sh` |
| 烧录 app | `bash scripts/esp_flash_app.sh` |
| 监控验证 | `ESP_MONITOR_SUCCESS_RE="<关键字>" bash scripts/esp_monitor.sh` |
| 查看分区表 | `bash scripts/esp_partition_info.sh` |
| 全量烧录 | `idf.py -p <PORT> flash`（仅首次/分区变更，需二次确认） |

> 脚本内部已自动处理：IDF 环境 source、芯片校验、TTY 检测、esptool 路径回退。不要手动拼 `esptool.py` 命令。

---

## 触发条件

**Agent 必须在当前工作目录为 ESP-IDF 项目时自动加载本 skill。**

判定方法（满足任一即确认为 ESP-IDF 项目）：

| 判定方法 | 检测内容 | 说明 |
|---------|---------|------|
| 构建产物判定（最可靠） | `build/project_description.json` 文件存在 | 项目已构建，确认为 ESP-IDF 项目 |
| CMake 配置判定 | `CMakeLists.txt` 中包含 `include($ENV{IDF_PATH}/tools/cmake/project.cmake)` | ESP-IDF CMake 项目的标准入口 |
| 组件判定 | 项目根目录存在 `idf_component.yml` | ESP-IDF 组件项目 |

**不满足以上任一条件时，即使上下文提到 "build"、"flash" 等关键词，也不应加载本 skill。**

**加载后 agent 的行为：**
- 当用户表达功能开发意图（"实现 X 功能"、"修复 Y bug"、"添加 Z"）时，自动执行第 2~6 步的完整开发闭环
- 当用户仅请求构建、烧录、监控等单独操作时，执行相关步骤
- 功能开发闭环：改代码 → build → flash → monitor 确认日志 → 完成

---

## 开发闭环概览

```
用户意图：实现/修复/改进某功能
    │
    ▼
Step 2: 环境初始化（esp_env_setup.sh → source export.sh）
    │
    ▼
Step 3: 硬件检查（esp_port_detect.sh）
    │  - 串口空闲 + chip 匹配 → 继续
    │  - 任一失败 → 停止，反馈人类
    │
    ▼
Step 4: idf.py build
    │  - 构建失败 → 必须修复，不得跳过
    │
    ▼
Step 5: 定向烧录 app（esp_flash_app.sh）
    │  - 若 partitions.csv 有变更 → 必须全量烧录
    │
    ▼
Step 6: esp_monitor.sh — 暂存 + 分析日志
    │  - 自动区分 TTY/非 TTY
    │  - 检查崩溃/异常模式
    │  - 对照成功判据确认功能日志
```

---

## 第 2 步：环境初始化

**规则：未确认 IDF_PATH 有效前，禁止执行任何构建命令。**

`esp_env_setup.sh` 探测优先级（热路径优先，任一命中即停止）：

| 优先级 | 来源 | 说明 |
|--------|------|------|
| 1（热路径） | `build/project_description.json` | 直接读取 `idf_path` 字段，零扫描 |
| 2（替代热路径） | `build/config.env` | 读取 `IDF_PATH` 字段，文件更小 |
| 3 | 环境变量 `$IDF_PATH` | 检查是否已设置且有效 |
| 4（冷启动） | 全局 `idf.py` 搜索 | 搜索常见路径，多版本时提示用户选择，保存到 memory，然后执行首次构建以生成热路径缓存 |
| 5 | 固定路径回退 | `/opt/esp-idf`、`/usr/local/esp-idf`、`~/.espressif/esp-idf` |

**当 `build/` 目录存在时，路径 1 命中，跳过所有搜索逻辑。** 这是最常见场景（项目已构建过）。

```bash
# 运行环境探测脚本
bash scripts/esp_env_setup.sh
```

**脚本末行输出 `ESP_IDF_PATH_DETECTED=<path>`，后续步骤通过此变量引用 IDF 路径。**

**冷启动流程**：没有 `build/` 时，脚本搜索 IDF 安装 → 多版本时提示用户选择（通过 `ESP_IDF_CHOICE=<N>` 环境变量） → 保存偏好到 memory → 执行 `idf.py build` 生成 `build/` 缓存 → 后续调用全部命中热路径。

**若探测失败，agent 必须停止并向人类报告具体原因，不得跳过。**

**日常使用中，直接 source 环境即可：**

```bash
# 从 esp_env_setup.sh 获取探测到的路径，然后 source
IDF_PATH_DETECTED=$(bash scripts/esp_env_setup.sh 2>/dev/null \
  | grep '^ESP_IDF_PATH_DETECTED=' | cut -d= -f2-)
source "${IDF_PATH_DETECTED}/export.sh"

# 验证初始化成功
idf.py --version
```

> `esp_flash_app.sh` / `esp_monitor.sh` / `esp_port_detect.sh` 内部已自动 source 环境，直接调用即可，无需手动初始化。

---

## 运行时环境变量约定

**以下变量在步骤执行过程中动态确定，禁止在 SKILL 中硬编码：**

| 变量 | 来源 | 用途 |
|------|------|------|
| `IDF_PATH_DETECTED` | `esp_env_setup.sh` 末行输出 | source export.sh 的路径 |
| `PORT` | `esp_port_detect.sh` 探测 | flash/monitor 串口 |
| `CHIP` | `build/flasher_args.json` 中 `"chip"` 字段 | esptool.py --chip 参数 |
| `APP_BIN` | `build/flasher_args.json` | 待烧录的 app 二进制 |
| `APP_OFFSET` | `build/flasher_args.json` 中 app 分区偏移 | esptool write_flash 地址 |
| `IDF_TARGET` | `sdkconfig.defaults` 中 `CONFIG_IDF_TARGET` | 芯片架构 |

脚本已封装变量获取逻辑，直接调用脚本即可，无需手动提取。

---

## 第 3 步：硬件探测与安全检查

**在任何 flash/monitor 操作前，必须执行此检查：**

```bash
bash scripts/esp_port_detect.sh
```

检查项目：
| 检查项 | 期望值 | 失败处理 |
|--------|--------|---------|
| 串口设备存在 | `/dev/ttyACM*` 或 `/dev/ttyUSB*` | 停止操作，提示接入设备 |
| 串口未被占用 | `lsof /dev/ttyXxx` 无输出 | 列出占用进程，提示 `kill -9 <PID>` |
| IDF_TARGET 匹配 | sdkconfig `CONFIG_IDF_TARGET` == flasher_args.json chip | 停止操作，必须人工确认 |
| chip 参数一致 | `flasher_args.json` chip 字段与目标板匹配 | 停止操作 |

**若任一检查失败：必须停止危险操作并向人类反馈，严禁自动继续。**

---

## 第 4 步：构建

```bash
idf.py build

# 验证构建成功
ls -la build/*.bin   # 确认 app bin 存在且时间戳为最新
```

**构建成功判据：**
- `idf.py build` 返回码为 `0`
- `build/*.bin`（主 app binary）存在且 mtime 为刚才生成
- 无 `error:` 关键字在输出中（warning 可接受）

---

## 第 5 步：分区与烧录策略

### 5.1 查看当前分区表

```bash
cat partitions.csv

# 或用脚本解析
bash scripts/esp_partition_info.sh
```

**关键分区信息从 `build/flasher_args.json` 动态读取**：
```bash
python3 -c "
import json
d = json.load(open('build/flasher_args.json'))
for addr, f in d['flash_files'].items():
    print(f'{addr}  {f}')
"
```

### 5.2 烧录决策树

```
存在 OTA 分区?
  YES → 优先仅烧录 app 分区（不全量烧录）
    ├─ 正常迭代开发  → 使用 esptool 定向写 app 分区（偏移从 flasher_args.json 读取）
    └─ 首次烧录/分区表变更/出问题 → 全量烧录（需二次确认）
  NO  → idf.py flash（全量）
```

### 5.3 推荐：定向烧录 App 分区（日常开发）

`esp_flash_app.sh` 会在**本进程**内自动 `source` ESP-IDF 的 `export.sh`（通过 `esp_env_setup.sh`），因此 **Agent 新开 bash 直接跑脚本也会带上 `esptool.py`**，无需依赖"上一步已 source"的 shell 状态。

```bash
bash scripts/esp_flash_app.sh
```

若本机 IDF 不在默认探测路径，请先导出其一再执行：

```bash
export IDF_PATH=/你的/esp-idf
bash scripts/esp_flash_app.sh
```

`esp_flash_app.sh` 已封装所有参数读取和命令拼接，不要手动构造 `esptool.py` 命令。

### 5.4 全量烧录（危险操作，需二次确认）

```bash
# ⚠️ 危险操作：会覆盖 bootloader、分区表、otadata
# 必须在以下场景才使用：
#   1. 首次烧录新板子
#   2. 修改了 partitions.csv
#   3. 修改了 sdkconfig.defaults 中的分区相关配置
#   4. app 定向烧录后设备无法启动

PORT=$(ls /dev/ttyACM* /dev/ttyUSB* 2>/dev/null | head -1)
echo "⚠️ 即将执行全量烧录，这会覆盖 bootloader 和分区表"
echo "确认继续请输入 YES: "
read CONFIRM
[ "$CONFIRM" = "YES" ] && idf.py -p "$PORT" flash || echo "已取消"
```

---

## 第 6 步：调试与日志监控

### 6.1 关键认知：`idf.py monitor` 暂存日志时要区分 TTY 场景

**`idf.py monitor` 启动后会从设备复位起、从 Bootloader 开始打印全部串口日志**，包括：
- Bootloader 启动信息（分区表、应用描述）
- ESP-IDF 启动日志（CPU/PSRAM/heap 初始化）
- 应用层日志（`ESP_LOGI/W/E` 全部）

**Agent 的正确做法（关键）：不要交互式启动 monitor 再 Ctrl+] 退出**——这会丢失启动阶段的日志、且 agent 看不到完整输出。  
**注意：`idf.py monitor` 依赖标准输入为 TTY。** 在交互终端可以直接重定向到文件；在脚本/自动化（无 TTY）场景，需要先用 `script -q -c` 分配伪终端再暂存日志。

### 6.2 推荐：使用 `esp_monitor.sh` 一键暂存 + 分析（Agent 首选）

**Agent 应使用 `esp_monitor.sh` 脚本执行日志采样和分析，不要手动拼 monitor 命令。**

脚本自动完成：TTY 检测 → `source` IDF → 启动 monitor → 超时采样 → 崩溃检查 → 成功判据 grep，最后输出结构化结论。

```bash
# 基础用法（自动探测串口，采样 30s，filter "*:I"）
bash scripts/esp_monitor.sh

# 指定串口 + 采样时长（如新功能需要更长时间观察）
bash scripts/esp_monitor.sh /dev/ttyACM0 60

# 【重要】按任务自定义成功判据 —— agent 必须根据当前功能传入关键字
ESP_MONITOR_SUCCESS_RE="SHT30 read|temperature:.*[0-9]+" \
  bash scripts/esp_monitor.sh

# 提高日志级别排查问题（debug 或单模块 verbose）
ESP_MONITOR_FILTER="*:D" bash scripts/esp_monitor.sh
ESP_MONITOR_FILTER="MyModule:V *:I" bash scripts/esp_monitor.sh

# 仅暂存不分析（agent 自行 grep 复杂模式时用）
ESP_MONITOR_NO_ANALYSIS=1 bash scripts/esp_monitor.sh
```

**Agent 使用指南：**

| 场景 | 命令 | 说明 |
|------|------|------|
| 烧录后验证功能 | `ESP_MONITOR_SUCCESS_RE="<功能关键字>" bash esp_monitor.sh` | 传入当前任务的成功判据，脚本会 highlight 匹配行 |
| 检查是否崩溃 | 默认执行（无需额外参数） | 脚本自动检查崩溃模式 |
| 排查启动问题 | `ESP_MONITOR_TIMEOUT=15 bash esp_monitor.sh` | 启动日志在头 10-15s，缩短采样 |
| 长时间观察周期性数据 | `bash esp_monitor.sh <port> 120` | 延长到 2min，覆盖多轮采集上报 |
| 只抓原始日志 | `ESP_MONITOR_NO_ANALYSIS=1 bash esp_monitor.sh` | 然后 agent 自行 `grep` 复杂模式 |

**返回值判断：**
- 退出码 `0` → 无崩溃，分析通过（成功判据匹配与否不影响退出码，需看 stdout）
- 退出码 `1` → 发现崩溃/异常 **或** 脚本运行错误（如串口不存在）
- 脚本 stdout 末尾输出 `ESP_MONITOR_LOGFILE=<path>` 和 `ESP_MONITOR_CRASH_FOUND=true/false`，agent 可据此判断

**注意事项：**
- `idf.py monitor` 需要独占串口；先确保串口空闲（`esp_port_detect.sh` 已包含占用检查）
- `esp_flash_app.sh` 烧录后设备自动硬复位，紧接着跑 `esp_monitor.sh` 即可抓到完整启动日志
- 如需从启动开始抓日志但设备已在运行，先硬复位：`esptool.py --port <PORT> --before default_reset --after hard_reset chip_id`
- `--print_filter` 对应 `ESP_MONITOR_FILTER`，常用：`"*:I"` / `"*:D"` / `"MyModule:V *:I"`

### 6.3 交互式启动（只在你需要人工观察时用）

```bash
source "${IDF_PATH_DETECTED}/export.sh"
PORT=$(ls /dev/ttyACM* /dev/ttyUSB* 2>/dev/null | head -1)
idf.py -p "$PORT" monitor
```

退出监控：`Ctrl+]`。**Agent 不应使用此方式**——agent 看不到流式输出，也无法 Ctrl+]。

### 6.4 日志级别约定

| 阶段 | 日志级别 | 配置方式 |
|------|---------|---------|
| 新功能开发 | DEBUG | `idf.py menuconfig` → Component config → Log output → Default log verbosity → Debug |
| 功能验证中 | INFO (默认) | sdkconfig 默认值 |
| 功能稳定后 | WARNING 或 ERROR | 降级后提交 |

### 6.5 功能成功判据模板

在 monitor 日志中确认以下关键字存在（按实际功能调整）：

```
# 连接成功示例（MQTT/HTTP/BLE 等，按实际协议替换）
I (XXXX) <ProtocolTag>: Connected to broker/server

# 数据上报成功示例
I (XXXX) <CollectorTag>: data uploaded/sent

# 数据存储正常示例
I (XXXX) <StorageTag>: written/saved

# 无崩溃/重启标志
# ✗ 不应出现: Guru Meditation Error / Task watchdog / Stack overflow
```

---

## 待人类确认项

以下信息无法自动推断，需人工确认后再操作：

| 编号 | 项目 | 确认方式 |
|------|------|---------|
| C1 | 实际串口设备 | `ls /dev/ttyACM* /dev/ttyUSB*` |
| C2 | 烧录波特率 | 与 USB-JTAG/UART 桥片匹配（通常 2000000，部分板子更低） |
| C3 | 是否首次烧录 | 首次烧录需全量 flash（含 bootloader、分区表） |
| C4 | OTA 当前活跃分区 | `idf.py partition-table` 或 monitor 启动日志 |
| C5 | esptool.py 在 PATH | source export.sh 后 `which esptool.py` |
| C6 | IDF_PATH | 运行 `esp_env_setup.sh` 查看探测结果 |

---

## 失败处理手册

| 错误 | 原因 | 处置 |
|------|------|------|
| `idf.py: command not found` | 未 source export.sh | 先运行 `esp_env_setup.sh` 获取路径，再 `source <IDF_PATH>/export.sh` |
| `No serial ports found` | 设备未连接/驱动未加载 | 检查 USB 连接，`lsmod \| grep cdc_acm` |
| `serial.serialutil.SerialException: [Errno 16] Device or resource busy` | 串口被占用 | `lsof /dev/ttyACM*` → `kill -9 <PID>` |
| `Chip mismatch` | chip 参数错误 | 检查 `build/flasher_args.json` 中 chip 字段与实际芯片是否一致 |
| `A fatal error occurred: Failed to connect` | 设备未进入下载模式 | 手动 Boot + Reset，或检查 `--before default_reset` |
| `Stack overflow detected` | Task 栈不足 | 检查 `configTASK_STACK_DEPTH`，增大对应 Task 栈大小 |
| `Guru Meditation Error: Core 0 panic` | 空指针/越界/ISR 栈溢出 | 用 `idf.py monitor` 查看回溯，`xtensa-esp-elf-addr2line` 定位 |
| app 定向烧录后设备无法启动 | 分区表变更但未全量烧录 | 全量烧录（需二次确认） |
