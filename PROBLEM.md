# TernSwap — 潮汐站仪器预约 Flutter 接口联调缺陷修复（困难）

## 背景
TernSwap 是虚构潮汐观测站员工用的 Flutter 移动客户端，用来浏览仪器目录并预约时段、取消预约。服务器接口叫 Tidebank `/v1`，有分页目录（cursor）、版本号、幂等键、预约 held/cancelled 生命周期、409/422/503/timeout 等错误。工作区自带 `http` 包和公开 widget 测试，默认目录为 `initial/`。

## 任务
在保持公开 API（`TernController` 的构造/方法/getter、模型与持久化格式、提示码常量、公开 widget Keys）与离线优先语义的前提下，修复接口联调缺陷，使 reference 级行为在真实 Flutter widget 测试与独立 HTTP 接口测试下稳定通过，并保留既有功能。

## 真实缺陷（initial）
1. **目录分页非原子/丢缓存**：`loadCatalog()` 只取第一页就覆盖旧目录；中途失败会清空已经保存的好缓存、留下半目录，或者吞掉错误。应遍历所有页、暂存后一次性提交；失败恢复旧完整目录；被删除项、版本更新、UTF-8 名称（无 charset 的 content-type）、畸形项、重复 cursor 等需正确。
2. **并发/单飞控制差**：重复点击刷新、并发 loadCatalog/loadMore、refreshReservations 与目录刷新会交叉写状态或返回乱序旧值；`syncing` 只字段布尔也会过早关闭。应串行/共享 single-flight，持有 operation 计数，旧 GET 不能覆盖较新本地状态。
3. **UTF-8 解码错**：`jsonDecode(response.body)` 按 latin1 猜中文名称；应该用 `utf8.decode(response.bodyBytes)`，保持 UTF-8 全部内容。路径 id 应 encodeComponent。
4. **outbox 重试换 key**：预约先写 outbox 后发送；503/超时/连接断开可能服务端已提交。initial 每次重试/恢复用新 key，造成重复预约；且并发 drain 可能重复发。应每次 intent 固定一个幂等 key，串行单飞 drain，transient 重试同一 key；终态422不重试；耗尽预算保留可恢复 pending/syncing 状态；崩溃后已 syncing 的重新武装同 key；收到已提交 hold 重放结果复用；同一次重复点击合并意图。
5. **取消状态机/冲突**：取消需幂等、网络失败保留本地记录可显式重试；409 时拉最新 server 版本供用户复核，第二次确认才成功；远端已取消显示 already_cancelled；本地已取消离线为 no-op；并发双击取消只发一个请求；冲突且刷新失败要正确报错。initial 对 stale/已取消/double tap等处理错误。
6. **持久化并发**：`StateStore.save` 删除旧文件再 rename，且多个异步保存可竞态共用同一 `.tmp`；应串行化保存、临时文件原子替换、失败清理、保留最后完整快照。
7. **UI 提示/离屏状态**：错误/notice 应在滚动列表顶部始终可见（pinned notice card）并可关闭；refresh/reserve/cancel 按钮在合法操作时不应被全局 `syncing` 锁死，保留必要禁用条件及可访问 Keys。最终修复不改后端 fake、不作弊。

## 验收标准（对应原单5条）
1. 完整题目：本 PROBLEM、初始 Flutter 工程、参考完整解、独立 verifier（`verifier/`）齐全。
2. 环境可独立稳定复现：见 ENVIRONMENT.md 的 Flutter 3.35.5/Dart3.9.2 离线 pub get + flutter test。
3. verifier 由独立黑盒测试组成，覆盖功能、回归、正确性及交互：32项，分组 baseline12/outbox10/cancel7/widget3；不读候选实现源码，不依赖候选自测。`reports/*.json`保留逐 check结果/原始输出。
4. 不完整实现/规避不过：`incomplete_new_key_per_attempt` 24/32 REJECTED、`bypass_silent_cancel_retry`29/32 REJECTED；不同正确实现 `alternative`32/32 ACCEPTED；initial5/32，reference32/32。详见 reports/ 和 verifier/REPORT.md。
5. RIGHTS.md 说明全部原创素材/代码、无真实数据/凭证/隐私、无未授权第三方；Pub 缓存仅测试/依赖，Flutter SDK 许可保留；授权覆盖 AI 训练/评估/改写。

## 关键行为示例
- B 组（12）：首次分页全量获取并持久化、refresh替换删除项更新版本、无charset UTF-8、坏item保留好缓存、中途失败不提交/恢复旧缓存、stuck cursor有界schema error、incremental loadMore、并发loadCatalog single-flight、syncAll顺序、旧响应不覆盖新状态、refreshReservations单项失败继续。
- T 组（10）：掉线已提交重试同key、503重放stored hold、timeout采纳hold、两503后成功只用一个key、耗尽预算 recoverable pending、422终态不重试、slot conflict终态slot_taken无残渣、并发/重复tap合并、崩溃恢复rearm同key。
- C 组（7）：普通取消持久化、stale cancel 409刷新复核二击成功、远端取消already_cancelled、double-tap单飞、临时失败保留再试、冲突且刷新失败正确报错、本地已取消离线no-op。
- U 组（3）：真实手机宽度widget渲染首载/刷新、掉线预约outbox、stale-review后二击取消。
