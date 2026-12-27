# 20691 环境与复现

- 实测 Windows 11；Flutter **3.35.5 stable** 位于 `D:\dev\flutter_windows_3.35.5-stable\flutter`；内嵌 Dart **3.9.2**；真实测试引擎 `flutter_tester.exe`（cache artifacts windows-x64）；依赖 `http 1.4.0` 等来自本地 pub cache `C:\Users\Zhangxu\AppData\Local\Pub\Cache`（镜像 pub.flutter-io.cn），`pubspec.lock` 已锁定。
- **离线命令（PowerShell，在本目录 `20691/` 或候选工作区）**
```powershell
$env:FLUTTER_ROOT='D:\dev\flutter_windows_3.35.5-stable\flutter'
$env:PUB_CACHE="$env:LOCALAPPDATA\Pub\Cache"
& "$env:FLUTTER_ROOT\bin\cache\dart-sdk\bin\dart.exe" pub get --offline
& "$env:FLUTTER_ROOT\bin\flutter.bat" test --no-pub
& "$env:FLUTTER_ROOT\bin\flutter.bat" analyze --no-pub
```
- 注意：不要把 `--no-version-check`传给 `dart pub get`；普通 `flutter --version`可能尝试 git fetch 更新，离线环境忽略。首次直接调用 flutter.bat 可用 `--no-version-check`（但不如上述内嵌 dart 路径稳）。
- 独立 verifier（自动清理 scratch，不改候选）：
```powershell
cd b2_20261228\20691
python verifier\verify.py --candidate solution\workspace --report reports\reference.json
python verifier\verify.py --candidate initial --report reports\initial.json
python verifier\verify.py --candidate verifier\variants\alternative\workspace --report reports\alternative.json
python verifier\verify.py --candidate verifier\variants\incomplete_new_key_per_attempt\workspace --report reports\incomplete_new_key_per_attempt.json
python verifier\verify.py --candidate verifier\variants\bypass_silent_cancel_retry\workspace --report reports\bypass_silent_cancel_retry.json
```
`verify.py` 只依赖 Python3 stdlib + Flutter SDK；将候选复制到 scratch（D盘空间充足178GB）、离线 pub get、替换 test 为 verifier 自带的隐藏 ternswap_eval_test.dart/tidebank_fake.dart、执行真实 flutter test 并解析 expanded 结果，全32项才ACCEPTED；不改候选。
- 截图：`evidence/screenshots/reference/` 6张真实 Flutter 渲染PNG（01_launch_empty、02_after_refresh、03a_slot_sheet、03b_before_cancel_tap、03_after_reserve、04_after_cancel_attempt），通过 verifier/capture_screenshots.py 对应真实 widget render；初始/其它变体未保留可读PNG，报告JSON为准，不做假图。
- 真实报告耗时：initial 37.63s、reference24.25s、alternative23.24s、incomplete40.45s、bypass21.47s。全部 Flutter test engine真实执行非静态假报。
- 未做：真实 Android APK/真机运行与照片（本机有 AndroidSDK/AVD候选但未被此子题用来正式验证）；不冒称。`windows/`/`android/`生成模板保留，交付zip不含`build/`、`.dart_tool/`、`.idea/`、`ephemeral/`等缓存。
