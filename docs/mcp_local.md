# 本地 MCP — horw/esp-mcp

社区版本地 Tools MCP，**不依赖 ESP-IDF v6.0**，可在 v5.x 上使用。本 skill 默认调度此 MCP 完成 build/flash/list_ports/pytest 等动作。

## 工具清单

| Tool | 作用 | 触发场景 |
|------|------|---------|
| `run_esp_idf_install` | 安装 ESP-IDF 依赖与工具链 | 首次部署环境 |
| `create_esp_project` | 创建新项目 | 用户"新建项目" |
| `setup_project_esp_target` | 设置目标芯片（esp32/c3/c6/s3） | 切换芯片型号 |
| `build_esp_project` | 编译（增量） | 任何代码修改后 |
| `list_esp_serial_ports` | 列出可用串口 | flash 前 |
| `flash_esp_project` | 全量烧录（含 bootloader/分区表） | 首次烧录、分区变更、无 OTA 项目 |
| `run_pytest` | 跑 pytest-embedded 测试 | CI / 回归 |

## 安装与配置

```bash
uv run python scripts/setup_mcp.py
```

脚本会：
1. 检测 `uv`
2. clone `https://github.com/horw/esp-mcp` 到 `~/tools/esp-mcp`（已存在则 `git pull`）
3. 自动探测 `IDF_PATH`，写入 `~/.claude.json` 的 `mcpServers.esp-run` 块
4. 幂等：重跑只更新

健康检查：
```bash
uv run python scripts/mcp_doctor.py
```

## 已知缺口与补丁

horw/esp-mcp 是 PoC，以下能力 MCP 暂未提供，本 skill 用 Python 薄封装补齐：

| 缺口 | 补丁脚本 | 何时退役 |
|------|---------|---------|
| 无 `monitor` 工具 | `scripts/monitor_supplement.py` | horw 加入 monitor tool 后 |
| 仅全量 flash，无 OTA 定向烧 app | `scripts/flash_app_supplement.py` | horw 加入 partial flash 后 |
| 列端口但不检查占用/芯片一致 | `scripts/port_safety_check.py` | horw 加入校验后 |

## 与官方 `idf.py mcp-server`（ESP-IDF v6.0+）的对照

| 维度 | horw/esp-mcp | 官方 `idf.py mcp-server` |
|------|--------------|--------------------------|
| IDF 版本 | 任意（v4.x/v5.x/v6.x） | **≥ v6.0** + EIM `mcp` feature |
| 维护 | 社区 PoC | 乐鑫官方 |
| 工具覆盖 | 含 `create_project`/`pytest`/`install` | 含 `clean_project` + project status resources |
| 多 IDF 并存 | `IDF_PATH` env 灵活切换 | 取决于激活 shell |

**迁移策略**：升级到 ESP-IDF v6.0 后，可把 `mcpServers.esp-run` 替换为 `esp-idf-eim`（用 `eim run "idf.py mcp-server"`）。本 skill 的工作流文档与脚本对二者均兼容（工具名差异由 SKILL.md 路由层处理）。

## 故障排查

| 症状 | 排查 |
|------|------|
| `claude mcp list` 无 esp-run | 跑 `setup_mcp.py` 或检查 `~/.claude.json` |
| 调用 build 报 `IDF_PATH not set` | 编辑 `mcpServers.esp-run.env.IDF_PATH` 改成实际路径 |
| `uv` not found | `curl -LsSf https://astral.sh/uv/install.sh \| sh` |
| Tool 调用超时 | 首次 build 慢；horw MCP 不流式输出，等几分钟 |
