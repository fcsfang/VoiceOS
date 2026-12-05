---
status: in_review
started: 2026-12-05
updated: 2026-12-06
branch: codex/daily-reading-integration-20261206
pr: https://github.com/fcsfang/VoiceOS/pull/291
owner: codex
---
# 笔记跨段选中与复制

笔记正文和材料内的笔记共用阅读选区。可以从某段的任意字开始拖选，跨越正文、章节标题和行内批注，保留所选文字与段落换行。正文获得焦点后，可用 Command-A 全选正文。正文内的定位与讨论动作继续从原入口执行。

## 验证

隔离资料库通过原生鼠标与键盘操作验证了正向和反向的部分段落拖选、中间批注、全选复制以及两处笔记入口。核对了历史批注定位、颜色标记和窄窗口排版。调试构建、签名发布构建与架构检查通过。
