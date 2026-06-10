# 工作流 C：编译 → 烧录 → 监控验证

**目标**：把当前项目编译，安全烧录到目标板，抓启动日志验证功能。

## 触发关键词

`编译 / build / 烧 / flash / 跑起来 / 验证日志 / monitor`

## 步骤总览

```
1. 编译                horw  build_esp_project
2. 安全闸              python scripts/port_safety_check.py
3. 烧录决策树
   ├ OTA 项目（迭代） python scripts/flash_app_supplement.py
   └ 首次/分区变更    horw  flash_esp_project   (⚠ 二次确认)
4. 监控验证            python scripts/monitor_supplement.py
                       --success-re "<功能关键字>" --timeout 30
```

## 1. 编译

调用 horw `build_esp_project`。**失败必须修复，不得跳过**。

构建成功判据：
- 返回 0
- `build/*.bin` 主 app binary 存在且 mtime 为刚才生成

## 2. 烧录前安全闸

```bash
uv run python scripts/port_safety_check.py
```

检查项：
| 检查 | 失败处理 |
|------|---------|
| 串口存在 | 提示用户接入设备 |
| 串口未被占用 | 列出占用进程，提示 `kill -9 <PID>` |
| `build/flasher_args.json` chip == `sdkconfig` CONFIG_IDF_TARGET | 停止，提示 `idf.py set-target` 后重建 |

任一失败必须停止，不得自动继续。

## 3. 烧录决策树

```
存在 OTA 分区?  (build/partition_table/partition-table.csv 含 ota_0/ota_1)
  YES → 优先 app 定向烧（不动 bootloader/分区表/otadata）
    ├ 正常迭代          → scripts/flash_app_supplement.py
    └ 出问题/分区表变更 → horw flash_esp_project（全量，二次确认）
  NO  → horw flash_esp_project （全量）
```

### 何时必须用全量烧录

- 首次烧录新板子
- 修改了 `partitions.csv`
- 修改了 sdkconfig 中分区相关配置
- app 定向烧录后设备无法启动

全量烧录是危险操作（会覆盖 bootloader + 分区表 + otadata），调用 horw `flash_esp_project` 前必须向用户二次确认。

## 4. 监控验证

```bash
uv run python scripts/monitor_supplement.py \
    --success-re "<当前任务的成功判据正则>" \
    --timeout 30
```

输出 JSON：
```json
{
  "logfile": "/tmp/esp_monitor_xxx.log",
  "crash_found": false,
  "crash_patterns": [],
  "success_matched": true,
  "exit_code": 0
}
```

### 成功判据模板（按实际功能替换）

```
连接成功:  I (XXXX) <ProtocolTag>: Connected
数据上报:  I (XXXX) <CollectorTag>: data uploaded
存储正常:  I (XXXX) <StorageTag>: written
✗ 不应出现: Guru Meditation / Task watchdog / Stack overflow
```

### 日志级别约定

| 阶段 | 级别 | 配置方式 |
|------|------|---------|
| 新功能开发 | DEBUG | `idf.py menuconfig` → Component config → Log output → Default log verbosity → Debug |
| 验证中 | INFO | sdkconfig 默认 |
| 稳定后 | WARNING/ERROR | 降级后提交 |

## 失败处理手册

| 错误 | 原因 | 处置 |
|------|------|------|
| `idf.py: command not found` | MCP env 中 IDF_PATH 未设 | 编辑 `~/.claude.json` 的 `mcpServers.esp-run.env.IDF_PATH` |
| `No serial ports found` | 设备未连接/驱动未加载 | 检查 USB；`lsmod \| grep cdc_acm` |
| `Device or resource busy` | 串口被占用 | `port_safety_check.py` 输出占用 PID → `kill -9 <PID>` |
| chip mismatch | flasher_args 与 sdkconfig 不一致 | `idf.py set-target <chip>` 后重建 |
| `Failed to connect` | 设备未进入下载模式 | 按 Boot + Reset；或检查 `--before default_reset` |
| `Stack overflow detected` | Task 栈不足 | 增大对应 task 栈大小 |
| `Guru Meditation Error: Core 0 panic` | 空指针/越界/ISR 栈溢出 | monitor 看 backtrace；`xtensa-esp-elf-addr2line` 定位 |
| app 定向烧后设备无法启动 | 分区表变更未全量烧 | 全量烧录（二次确认） |

## 待人类确认项

| 编号 | 项 | 确认方式 |
|------|----|---------|
| C1 | 实际串口 | `ls /dev/ttyACM* /dev/ttyUSB*` |
| C2 | 烧录波特率 | 板子的 USB-JTAG 桥片规格（通常 2000000，部分 460800） |
| C3 | 是否首次烧录 | 首次必须全量 flash |
| C4 | OTA 活跃分区 | `idf.py partition-table` 或 monitor 启动日志 |
