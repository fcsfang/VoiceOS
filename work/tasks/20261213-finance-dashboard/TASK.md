---
status: in_review
started: 2026-12-13
updated: 2026-12-13
branch: codex/finance-dashboard-20261213
pr: 308
owner: Codex
---
# 财务看板重做
## 目标与范围
四个阅读视图展示净资产、现金与待还、收支和未来安排。原写入操作集中在管理入口。
## 决策
复用现有存储与财务口径，保留隐私模式、随手记及纠错。无历史时不虚构变化。
## 当前状态
基于 3fea3df9，已完成原生界面和隔离验证。无关快捷指令生成器 PR #307 不在范围内。
## 下一步
审阅 [PR #308](https://github.com/fcsfang/VoiceOS/pull/308)，待授权合并。
