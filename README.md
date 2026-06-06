# esp-dev-skill

ESP-IDF 项目开发 Skill —— 为 Claude Code / Cursor 等 Agent 提供固件 build、flash、monitor 的工作流指引和自动化脚本。

## 安装

### 方式一：对话安装（推荐）

在 Claude Code / Cursor 中对 Agent 说：

> 帮我安装这个 skill：https://github.com/woshinideba1425/esp-dev-skill

### 方式二：Git Clone

```bash
cd your-esp-project
mkdir -p .cursor/skills
git clone https://github.com/woshinideba1425/esp-dev-skill.git .cursor/skills/esp-dev-skill
```

安装后，Agent 检测到当前工作目录为 ESP-IDF 项目时，会自动加载本 skill 并遵循 build → flash → monitor 开发闭环。

### 方式三：手动复制

将本仓库中的 `SKILL.md` 和 `scripts/` 目录复制到项目的 `.cursor/skills/esp-dev-skill/` 下即可。

## 触发条件

Agent 在以下任一条件满足时自动加载：

| 判定方法 | 检测内容 |
|---------|---------|
| 构建产物 | `build/project_description.json` 存在 |
| CMake 项目 | `CMakeLists.txt` 包含 `include($ENV{IDF_PATH}/tools/cmake/project.cmake)` |
| IDF 组件 | 项目根目录存在 `idf_component.yml` |

## 开发闭环

```
改代码 → 环境探测 → 硬件检查 → build → flash → monitor
```

Agent 会依次调用：

| 步骤 | 脚本 | 说明 |
|------|------|------|
| 环境初始化 | `esp_env_setup.sh` | 热路径直接读 `build/project_description.json`，零扫描 |
| 硬件检查 | `esp_port_detect.sh` | 串口扫描、芯片校验、占用检测 |
| 构建 | `idf.py build` | |
| 定向烧录 | `esp_flash_app.sh` | OTA-safe，仅写 app 分区 |
| 日志验证 | `esp_monitor.sh` | 自动区分 TTY/非TTY，崩溃检测，成功判据匹配 |

## 脚本概览

| 脚本 | 用途 |
|------|------|
| `esp_env_setup.sh` | IDF 环境探测与初始化 |
| `esp_port_detect.sh` | 串口探测与安全检查 |
| `esp_flash_app.sh` | 定向烧录 App 分区 |
| `esp_monitor.sh` | 日志暂存与分析 |
| `esp_partition_info.sh` | 分区表信息展示 |

## 兼容 Agent

Claude Code、Cursor、Codex CLI 等支持 Agent Skills 协议的运行时。

## License

Apache-2.0
