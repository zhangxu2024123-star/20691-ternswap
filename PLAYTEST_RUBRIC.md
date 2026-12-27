# TernSwap 自动/人工验收评分 Rubric（非真实客户反馈）

总分100，建议通过≥85且无硬否决；以下为可选独立Agent/人工复核。自动真实 verifier分作为客观主轴（本包报告32项）。
- F1 目录分页一致性（15）：首次/刷新/UTF-8/坏项/中间失败/stuck cursor。
- F2 并发与新鲜度（15）：single-flight、旧响应不覆盖、single-flight取消、同步汇总。
- F3 outbox幂等（20）：同一intent固定key、503/timeout/连接断开重放、422不重试、耗尽保留、崩溃重arm、并发drain、重复tap合并。
- F4 取消状态机（15）：普通取消、409拉新复核二击、already_cancelled、本地已取消no-op、双击单飞、临时失败重试、冲突刷新失败。
- F5 持久化/UI（15）：StateStore串行原子、无数据丢失、notice pinned/dismiss、snackbar/keys、滚动可达、无console error。
- Q1 工程质量（10）：只改必要范围、无硬编码样例、无绕过篡改官方fake/测试、analyze干净。
- Q2 权利完整（10）：来源授权/无隐私凭据/文档可复现。
硬否决：伪造通过、修改 verifier 或隐藏测试、删功能、只硬编码测试输入、引入真实凭证或拷贝未授权素材视为0分。
建议真实运行：先跑 `verifier/verify.py`，再 reviewer按上述项评价代码质量；这并非真人实测或平台评分。样本操作：点击 Refresh，等待目录加载；点仪器卡槽位，输入 holder 后预约；offline 场景下重试；取消；stale冲突按提示刷新确认再取消。
