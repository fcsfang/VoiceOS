# 财务中心开发（任务书 2026-12-02）

- 任务书 [docs/product/finance/开发任务书.md](../../../docs/product/finance/开发任务书.md)，界面参考 [docs/product/finance/界面参考.md](../../../docs/product/finance/界面参考.md) 与 references/ 七张原图。
- 技术基线 origin/main `8f6d6b5`（schema 83，迁移包 54）。程序分支 `codex/finance-center-20261202`，起点 spec 归档提交 `76ca6ba`。
- 候选整合：#272（个人财务首版，OPEN、MERGEABLE）全量整合；#277（导航混笔记，OPEN、CONFLICTING）只提取财务入口与路由差异，其余留给原 PR。两项原 PR 的最终处置由用户决定。
- 交付边界：每个里程碑止于候选构建、验收材料与 PR；不自行合并；不动日常库 `~/Library/Application Support/VoiceOS` 与 `dist`。

## 波次与单位

| 波次 | 单位 | 任务书行 | 内容 | 状态 |
| --- | --- | --- | --- | --- |
| 0 | F01 候选整合 | F01 | 整合 #272 全量与 #277 财务路由；统一迁移、导入预览与错误反馈；数据形状契约提交 | 完成（已校验） |
| 1 | F02 账户与快照 | F02 | 账户、余额观测、净资产；本里程碑唯一 schema 与包格式写者 | 完成（待校验） |
| 1 | F03 导入去重纠错 | F03 | 平台交易键、跨平台配对、重导净增 0、修正可回溯 | 待办 |
| 1 | F04 分类与预留 | F04 | 必要/非必要/待分类、独立标记、预留与可分配资金 | 待办 |
| 2 | F05 总览 | F05 图 1 | 净资产与趋势、两列关键数字、一条洞察、金额隐藏 | 待办 |
| 2 | F05 详情 | F05 图 4、5 | 资产详情与收支详情 | 待办 |
| 3 | 里程碑 1 收口 | — | 整树门禁、隔离库真机验收、候选构建、PR | 待办 |
| 后续 | F06–F08 | 阶段二 | 现金流、投资、目标；独立验收与 PR | 待办 |
| 后续 | F09–F11 | 阶段三 | 补录、AI 助手、XIRR；独立验收与 PR | 待办 |

## 规则

- 构建与测试经 `/tmp/voiceos-swift-build.lock`（mkdir 自旋），任何时刻只跑一个 swift 构建；只认真实退出码，不经管道。
- 代码单元用 poteto-agent（fable max）；验证者非作者、换模型族（Opus 5.5）；编排者读 diff 与证据，不只看摘要。
- 验收只用隔离资料库副本与只读连接；不打印密钥；产品代码不硬编码绝对路径；证据只用合成或脱敏数据。
- 定时唤醒 cron 的 prompt 含「财务中心程序唤醒」；全部里程碑交付完成后删除。
- 日志与状态记录任何情况下不删。每波更新本卡与 CHECKPOINTS.md（UTC），提交到程序分支。

## 当前状态（2026-12-02）

程序开工。波 0（F01）完成并经编排者独立校验（`4e1abbf`）：整合 #272 全量（`d564a51`，与 #272 分支 Sources/Tests 逐字节一致），摘取 #277 财务入口与路由（`0adad1b`，仅 WorkspaceView、WeeklyReviewView、MonthlyFinanceView 三文件，目标与笔记部分排除），迁移与导入预览回归（`5d16b42`），数据形状契约（`09563b8`：账户、余额观测、导入候选、预留、快照，未知金额用 optional）。schema 84、迁移包 55；本机重跑门禁：构建 0、622 项测试 0 失败、架构检查 0。迁移号预分配：F02=85、F03=86、F04=87。

## 下一步

波 1a：F02（账户、余额观测、净资产，迁移 85，包格式 56）在程序分支实施（已派发）。F02 校验通过后并行波 1b：F03（迁移 86）与 F04（迁移 87）。F05 资产详情接手 FinanceAssetsView，届时退役 finance_positions 的 UI 写入。

## 链接

- 规格与参考图：`docs/product/finance/`
- 候选 PR：[#272](https://github.com/fcsfang/VoiceOS/pull/272)、[#277](https://github.com/fcsfang/VoiceOS/pull/277)