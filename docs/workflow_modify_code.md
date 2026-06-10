# 工作流 B：改代码

**目标**：用户提出功能/修复意图，agent 用原生 Edit/Read 修改源码，且在涉及 ESP-IDF API/配置时**先用 Documentation MCP 验证**。

## 触发关键词

`改 / 实现 / 修 / 添加 / 重构 / 调 / 配置`

## 步骤

1. **理解意图** —— 必要时 Read 相关文件
2. **查文档**（如改动涉及 ESP-IDF API/Kconfig/分区/外设）→ 走 [workflow_query_docs.md](workflow_query_docs.md)
3. **编辑** —— 用 Edit/Write 改动源码
4. **下一步指引** —— 改完后告知用户进入 [workflow_build_flash.md](workflow_build_flash.md)

## 高风险改动 — 必须先查 Doc MCP

| 改动类型 | 为什么必须查 | 查什么 |
|---------|------------|-------|
| 修改 `sdkconfig.defaults` | Kconfig 选项语义跨版本可能变 | 该选项的依赖与默认值 |
| 修改 `partitions.csv` | 分区表错误会让设备无法启动 | 分区类型/子类型/大小约束 |
| 修改 `idf_component.yml` | 组件版本约束 | 目标版本是否兼容当前 IDF |
| 调用未用过的外设 API | API 命名/签名跨芯片不同 | 该 API 在当前 chip target 下是否支持 |
| 改 `CMakeLists.txt` | IDF 构建系统语义敏感 | `idf_component_register` 参数语义 |

## 反模式

- ✗ 改 Kconfig 不查文档凭"看起来对"提交
- ✗ 改 partitions.csv 不警告用户"必须全量烧录"
- ✗ 用其他芯片的 API 给当前 chip target 写代码（如把 esp32 的 RTC API 用在 esp32-c3）

## 改动后立即提醒用户

```
"已修改 X 文件。
 - sdkconfig 变更 → 下一步需 idf.py reconfigure
 - partitions.csv 变更 → 下一步必须全量烧录（horw flash_esp_project，需二次确认）
 - 仅 app 代码 → 进入 workflow_build_flash.md 即可"
```
