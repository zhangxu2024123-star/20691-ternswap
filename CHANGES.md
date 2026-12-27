# 20691 设计/实现/验证轨迹（真实）

1. 原创题 **TernSwap**：离线优先潮汐站仪器预约 Flutter 客户端 + 独立 loopback Tidebank fake。初版工程 `initial/` 能 analyze 0 error、公开基础测试3/3过，但真实接口联调缺陷隐藏（目录只取第一页/坏时清空、UTF-8 latin1、outbox每次新key、取消409/已取消处理弱、StateStore竞态、UI notice离屏及syncing误禁等）。
2. 参考解 `solution/workspace`：修复 API UTF-8 & encodeComponent；StateStore写入串行 + 临时文件原子rename；TernController队列/单飞/代次计数/持久化outbox幂等key与重放/取消状态机/刷新版本保护/notice清理；TernApp notice pinned/可关闭/合理按钮可用性。
3. 独立 verifier：`verifier/ternswap_eval_test.dart` 32个黑盒测试（B12/T10/C7/U3）+ `tidebank_fake.dart` loopback http；仅使用公开控制器/模型/UI keys，不import私有实现；安装 scratch 后以真实 flutter_tester 执行。
4. 真实运行中修过：第一次 debug_ref 30/32（用于定位测试/实现），最终 `reports/reference.json` 32/32；`initial`5/32；alternative修改持久化/重试调度不同正确实现32/32；incomplete_new_key_per_attempt24/32失败于重试幂等（T20-24,29及U02-03等8项）；bypass_silent_cancel_retry29/32失败于取消冲突/已取消语义3项，防规避有效。
5. 渲染证据：`verifier/capture_screenshots.py` 用 Flutter真实widget渲染导出6张 reference PNG；无真人试玩反馈、无假人工评价。所有 reports JSON保留原始结果；未将临时debug报告当最终证据。
