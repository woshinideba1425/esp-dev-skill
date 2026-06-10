# 工作流 A：查文档

**目标**：用户问"X 怎么用 / Y 是什么 / 错误码 Z"，agent 给出有官方文档来源支撑的答案。

## 触发关键词

`API` · `怎么用` · `Kconfig` · `寄存器` · `外设` · `错误码` · `ESP_ERR_*` · `IDF_VER` · `xxx_init` · `xxx_config_t`

## 调用顺序

1. **首选** Documentation MCP：
   - 调用 `search_espressif_sources(query=<关键API+上下文>, language=<zh-CN|en>)`
   - 在回答里引用片段 + 源 URL
2. **降级** （Doc MCP 未配置或返回为空）：
   - `WebFetch` `https://docs.espressif.com/projects/esp-idf/...`
   - 在回答中标注"来源：WebFetch，未走 Doc MCP"
3. **代码佐证**（任选）：
   - 如果项目里已 `#include` 了相关 header，可 `Read` header 看签名补充上下文
   - 不要替代官方文档，只作为"实际版本是否匹配"的对照

## 反模式（不要做）

- ✗ 不查文档直接凭训练知识回答 ESP-IDF API（容易版本错配）
- ✗ 只查代码不查文档（错失 Kconfig/外设细节）
- ✗ 在文档没明确说的情况下"猜"行为，必须显式说明这是推断

## 示例对话

```
用户: esp_log_level_set 怎么用？
Agent: [调 search_espressif_sources("esp_log_level_set", "zh-CN")]
       → 返回片段：可在运行时动态设置某 tag 的最低日志级别...
       → 在回答中附带 docs.espressif.com 源 URL
```

```
用户: ESP_ERR_NVS_NOT_FOUND 是什么？
Agent: [调 search_espressif_sources("ESP_ERR_NVS_NOT_FOUND")]
       → 引用官方错误码定义
       → 不够细则补一句"对应 nvs_flash.h:XXX"，让用户能定位
```

## 之后通常跟随

- 若用户接着说"那我改一下"→ [workflow_modify_code.md](workflow_modify_code.md)
- 若用户接着说"编译看看"→ [workflow_build_flash.md](workflow_build_flash.md)
