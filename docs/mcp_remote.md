# 远程 MCP — Espressif Documentation MCP

乐鑫官方 Documentation MCP，对最新 ESP-IDF 文档执行语义检索，返回片段 + 源 URL。**本 skill 在"查文档"工作流中优先调用此 MCP；未配置时自动降级到 WebFetch。**

## 工具

| Tool | 参数 | 返回 |
|------|------|------|
| `search_espressif_sources` | `query`（字符串）, `language`（`en`/`zh-CN`） | 相关文本片段列表 + 源 URL |

## 配置（已由 setup_mcp.py 自动完成）

跑过 `scripts/setup_mcp.py` 后，该 MCP 已自动注册到 `~/.claude.json`（用户作用域）。等价于：

```bash
claude mcp add --transport http --scope user espressif-docs https://mcp.espressif.com/docs
```

**首次使用需 OAuth 授权**（一次性）：

1. 重启 Claude Code，让它加载新 MCP
2. 在会话里给 agent 一句包含 "Refer to Espressif documentation" 的指令（例：`Refer to Espressif documentation: esp_log_level_set 怎么用`）
3. 浏览器自动弹出 → 点 **Sign in with GitHub** → **Authorize**
4. 关闭浏览器；token 自动回传到 Claude Code

验证：
```bash
claude mcp list                            # 看 espressif-docs 是否在列
uv run python scripts/mcp_doctor.py        # Documentation MCP registered ✓
```

`mcp_doctor.py` 会启发式检查 `~/.claude.json` 中是否存在名字或 URL 含 `espressif` 的 MCP 条目。

## 降级策略（未配置 Doc MCP 时）

按以下顺序兜底，让"查文档"工作流仍能交付答案：

1. `WebFetch https://docs.espressif.com/projects/esp-idf/zh_CN/latest/<chip>/...`
2. 直接搜索 docs.espressif.com 站点（关键词 + chip target）
3. 在回答中明确标注"未走 Doc MCP，结果来自 WebFetch"，避免误导

## 使用建议

- `language` 默认按项目语言推断：注释/README 是中文 → `zh-CN`；否则 `en`
- 一次 query 尽量包含关键 API 名 + 上下文，例如 `"esp_log_level_set ESP32-C6"` 比单写 `"log"` 命中率高
- 返回多个片段时，在回答中并列引用源 URL，让用户能追溯
