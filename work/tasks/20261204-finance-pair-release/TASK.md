---
status: in_review
started: 2026-12-04
updated: 2026-12-04
branch: codex/finance-review-release-20261204
parent: origin/main@17c7f774
pr: 287
owner: codex
---

# 财务账单配对核对和币种展示

接入基线分支中的已完成修复。导入后和月度收支都能核对账单配对。确认的自有账户转账再次导入时按原日期和金额去重。总览明确区分已登记的预留、实际负债余额及币种。

合并时保留主线补录入口与弹窗。沿用 schema 91。集成验证核对账单导入、配对确认和再次导入，实际打开隔离应用检查财务入口。
