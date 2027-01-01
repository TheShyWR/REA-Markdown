# 记忆沿革

仅记实质记忆变更，产品演变查[变更日志](../../CHANGELOG.md)。每个事件只记一次。

- 2026-12-24 | rebuild | 从 `d75e15f` 建立格式 1 的[分层入口](../PROJECT.md)，关联 DEC-001 至 DEC-011、GAP-001 至 GAP-005 和[首次发布基线归档](0.47.0-baseline.md)。依据为现役文档、Git、发布回执及分模块抽查。
- 2026-12-25 | update | 据 `2604f2a` 的独立盲测及 v0.47.0 源码复核，修订[数据流与附件](../ARCHITECTURE.md)、[恢复范围及公式条件](../DECISIONS.md)和[问题索引](../KNOWN_ISSUES.md)，补充 [GAP-001](../MEMORY_GAPS.md) 的模式对照，更新[交接](../HANDOFF.md)。保留原答、统计与发布快照。
- 2026-12-25 | update | 依据所有者 0.48.0 任务，在[交接](../HANDOFF.md)登记开发分支、五项 P0、单 BOM 实测与暂停自动发布的独立 PR 审计边界。
- 2026-12-25 | update | [DEC-012](../DECISIONS.md) 记录独立附件移动及重关联边界，据 Typora 对照和首轮原生故障注入更新交接。
- 2026-12-25 | update | 依据 0.48.0（50）解压包 Computer Use 对照和文件摘要补充 [GAP-001](../MEMORY_GAPS.md)，纠正文档，保留产品预期未决项。交接记录首轮完整回归。
- 2026-12-25 | update | [DEC-012](../DECISIONS.md) 补解压包验证。TOML 与嵌套地址顺序回归修复后重验，保留两次候选包及部分失败证据。
- 2026-12-25 | update | 以产品提交 `6eb26b7`、最终 ZIP 和实机记录更新约束、模块、问题索引、[入口](../PROJECT.md)及[审计交接](../HANDOFF.md)。仅为本地候选版，未建立发布快照。
- 2026-12-26 | update | PR #3 首轮审计三项复现。按 [DEC-013](../DECISIONS.md) 补窗口和正向批次检查，仓外保存旧包实测与确定性故障记录。
- 2026-12-27 | update | [DEC-014](../DECISIONS.md) 记录源及目标别名检查。核对中断前证据后完成解压包并发、标签、副本与符号链接验证，保留旧包误绑定记录。
- 2026-12-27 | update | 以产品提交 `dc03383` 关联新旧包、[验收](../../docs/VALIDATION.md)与[交接](../HANDOFF.md)。原 PR #3 等待第二轮审计，保留 0.47.0 正式快照和授权暂停状态。
- 2026-12-27 | update | 依据 PR #3 第二轮 P1 的独立复现、图片实际读取路径与 84 项对照，补充 [DEC-014、DEC-015](../DECISIONS.md)，登记 audit-2 验收位置。
- 2026-12-27 | update | `460e330` 对应第二轮修订包。按[验收记录](../../docs/VALIDATION.md)核对中断前后证据、草稿字节及 P0 回归，更新[交接](../HANDOFF.md)，保持未发布。
- 2026-12-29 | release | [0.48.0（50）发布快照](0.48.0-baseline.md) · 完成单次授权交付及回下载核验，更新入口和交接，保留后续自动发布暂停状态。
- 2026-12-29 | update | 按所有者要求明确[发布后归档流程](../../docs/RELEASING.md)，通过独立文档 PR 提交外部审查，更新[交接](../HANDOFF.md)与[未决项](../MEMORY_GAPS.md)。
- 2026-12-29 | update | [PR #4](https://github.com/TheShyWR/REA-Typora-Project/pull/4) 首轮审查（`04e61c1`）后，移除交接修订可延至下一版的旧规则，[交接](../HANDOFF.md)改为引导接续时在 GitHub 核实审查和合并状态。
- 2026-12-30 | update | GitHub 仓库由 `TheShyWR/REA-Typora-Project` 更名为 [TheShyWR/REA-Markdown](https://github.com/TheShyWR/REA-Markdown)。核对仓库 ID，更新本地 origin、现行链接与[交接](../HANDOFF.md)，保留原始历史证据。
- 2027-01-01 | update | 0.48.1 第一阶段在本地修复普通保存、首存及另存为并发覆盖，记录 [DEC-016](../DECISIONS.md) 和[自验范围](../../docs/VALIDATION.md)，待外部独立审计。
