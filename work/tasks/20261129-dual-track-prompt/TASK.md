---
status: in_progress
started: 2026-11-29
updated: 2026-11-29
branch: codex/dual-track-prompt-20261129
pr: -
owner: Codex
---
# 双轨互动分析提示词

## 目标

让模型通读双方转写，自主发现值得记录的互动，并解释它对用户理解和判断的影响。

## 范围与决策

改写双轨关联初稿、复核和定位修复的提示词。让模型按内容决定分析的深度、结构和关注点。双轨配对、关系标签及可回听的双方引文沿用现有存储契约。笔记正文、行动提取和原音频处理沿用当前实现。

## 当前状态

已改写提示词。20 项 Python 测试和架构边界检查通过。使用同一个合成双轨转写调用配置的模型，对照旧版和新版，均完成初步关联、独立核对及引文校验。新版说明了质疑的适用范围以及先测再决定的承诺边界。

## 下一步

提交后待评审集成。真实长录音和重叠讲话仍待验收。

## 验证

`python3 -m unittest discover -s scripts/tests -q` 与 `python3 scripts/tests/check_architecture.py`。
