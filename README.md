# 20691 · TernSwap — Flutter 移动端接口联调 · 困难 · 完整 B5 题包

原创虚构业务 **TernSwap**：供虚构潮汐观测站预订仪器的离线优先 Flutter 客户端，后端为同一工作区提供的模拟 HTTP 服务契约 Tidebank `/v1`。题目是真实接口联调缺陷修复：分页目录一致性、UTF-8 JSON 解码、版本保护、幂等预约 outbox 重试、取消冲突/已取消/本地已取消状态机、UI 交互及持久化并发。

**交付结构**
- `initial/`：故意有缺陷但可构建、可运行公共 widget 测试的 Flutter 3.35.5 工程（3/3 公共测试绿）；含 `lib/`、`test/`、`pubspec.yaml`、`pubspec.lock`。
- `solution/workspace/`：完整参考解；`solution/reference.patch`（unified diff）便于审阅。
- `verifier/verify.py` + `ternswap_eval_test.dart` + `tidebank_fake.dart`：独立黑盒 verifier，真实 Flutter test engine（flutter_tester）+ 只读 loopback HTTP fake；不 import/读候选实现。`verifier/variants/`：alternative（不同正确实现）及不完整/绕过变体。`reports/`：真实原始 JSON。`evidence/screenshots/reference/`：真实 Flutter 渲染 PNG。
- `PROBLEM.md`、`ENVIRONMENT.md`、`RIGHTS.md`、`CHANGES.md`、`HANDOFF.md`、`PLAYTEST_RUBRIC.md`、`verifier/REPORT.md`、`SHA256SUMS.txt`。

## 实测（Windows，Flutter 3.35.5 / Dart 3.9.2，离线 pub 缓存）

| 变体 | 结果 | 分组 |
|---|---|---|
| `initial` | **REJECTED 5/32** | baseline 2/12 · outbox 1/10 · cancel 2/7 · widget 0/3 |
| `solution/workspace`（reference） | **ACCEPTED 32/32** | 12/12 · 10/10 · 7/7 · 3/3 |
| `verifier/variants/alternative`（不同正确实现） | **ACCEPTED 32/32** | 全过 |
| `incomplete_new_key_per_attempt`（不完整修法） | **REJECTED 24/32** | baseline12/12但 outbox4/10、cancel7/7、widget1/3失败；重试换新幂等键等 |
| `bypass_silent_cancel_retry`（规避修法） | **REJECTED 29/32** | outbox10/10、baseline12/12但 cancel5/7、widget2/3失败（静默重试吞409/已取消语义） |

真实 verifier：`cd b2_20261228/20691` → `python verifier/verify.py --candidate solution/workspace --report reports/reference.json`；initial/变体同理。更多结果与 check ID 见 `reports/`、`verifier/REPORT.md`。6 张 reference Flutter 真渲染 PNG 在 `evidence/screenshots/reference/`。**无真人试玩反馈；全部为机器测试；未做真实 Android/iOS 设备运行**。
