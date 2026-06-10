---
name: esp-dev-skill
description: ESP-IDF 项目"查文档 → 改代码 → 编译烧录"三段闭环编排器。触发条件：当前项目为 ESP-IDF 项目（检测到 build/project_description.json 或 CMakeLists.txt 含 idf.py 引用 或 idf_component.yml）。本 skill 不自实现工具，而是调度 Documentation MCP（查文档）与 horw/esp-mcp（build/flash），缺口由少量 Python supplement 补齐。
source: project
license: Apache-2.0
---

# ESP-IDF Skill — MCP 编排路由

## 触发判定

满足任一即加载本 skill：

| 判定 | 检测 |
|------|------|
| 构建产物 | `build/project_description.json` 存在 |
| CMake 入口 | `CMakeLists.txt` 含 `include($ENV{IDF_PATH}/tools/cmake/project.cmake)` |
| 组件项目 | 根目录有 `idf_component.yml` |

不满足时即使上下文提到 build/flash 也**不**应加载。

## 工具清单（一句话索引）

| 类别 | 来源 | 详细文档 |
|------|------|---------|
| 远程：查文档 | Documentation MCP（`search_espressif_sources`） | [docs/mcp_remote.md](docs/mcp_remote.md) |
| 本地：build/flash/list_ports/pytest | horw/esp-mcp（7 个 tool） | [docs/mcp_local.md](docs/mcp_local.md) |
| 本地补丁（MCP 暂缺） | `scripts/monitor_supplement.py`、`scripts/flash_app_supplement.py`、`scripts/port_safety_check.py` | [docs/mcp_local.md](docs/mcp_local.md#已知缺口与补丁) |
| 安装与健康 | `scripts/setup_mcp.py`、`scripts/mcp_doctor.py` | [README.md](README.md) |

## 意图路由

根据用户意图选择工作流文档：

| 意图关键词 | 工作流 |
|-----------|--------|
| `API / Kconfig / 错误码 / 怎么用 / 寄存器` | [docs/workflow_query_docs.md](docs/workflow_query_docs.md) |
| `改 / 实现 / 修 / 添加 / 重构` | [docs/workflow_modify_code.md](docs/workflow_modify_code.md) |
| `build / 编译 / 烧 / flash / monitor / 验证` | [docs/workflow_build_flash.md](docs/workflow_build_flash.md) |
| 综合（"实现 X 功能并验证"） | 顺序执行：B → C；过程中遇到 API 不确定时穿插 A |

## 顶层决策（一行规则）

> 能让 MCP 做的事交给 MCP；MCP 没有的（monitor、OTA 定向烧、烧录前安全闸）才用 `scripts/*.py`；agent 自己能用 Edit/Read 解决的（看 partitions.csv、读 header）不要调脚本。

## 前置条件

首次使用前在仓库根目录跑一次：

```bash
uv run python scripts/setup_mcp.py    # 装 horw/esp-mcp + 引导配 Doc MCP
uv run python scripts/mcp_doctor.py   # 验证就绪
```

若 Doc MCP 未配置，本 skill 会在工作流 A 中自动降级到 WebFetch，不阻塞。
