# 20691 HANDOFF / 验收指引

- 完整参考解：`solution/workspace/`；修复说明可看 `CHANGES.md/PROBLEM.md`，unified diff `solution/reference.patch`；initial可运行但5/32 REJECTED，reference 32/32 ACCEPTED，alternative正确32/32 ACCEPTED；不完整/规避被拒（24/32、29/32）。
- 逐项B5验收：①题目说明/初始workspace/参考解/verifier齐全（本目录）；②离线 Flutter3.35.5真实运行，widget test真实；③verifier黑盒32项 API+fake HTTP+widget真实；④负例/替代证据；⑤RIGHTS来源授权。
- 原始证据：`reports/{initial,reference,alternative,incomplete_new_key_per_attempt,bypass_silent_cancel_retry}.json`；`evidence/screenshots/reference/*.png` 6张；verifier源代码。
- 复跑步骤见 ENVIRONMENT.md；运行目录建议 `b2_20261228/20691`。所有文档中文为主，代码注释英文；未调用平台/GitHub/飞书；未做真实Android/真机测试，仅 Flutter test engine与渲染PNG，不冒称。未完成：Android APK/真机运行（如需要可后续补，不影响当前题包主要验收）。
