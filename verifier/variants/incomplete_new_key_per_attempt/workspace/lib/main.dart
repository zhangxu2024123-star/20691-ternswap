import 'dart:io';

import 'package:flutter/material.dart';

import 'api_client.dart';
import 'state_store.dart';
import 'tern_app.dart';
import 'tern_controller.dart';

/// TernSwap entry point.
///
/// Build-time: `--dart-define=TERN_API=http://127.0.0.1:8787`
/// Runtime: `TERN_STATE_DIR` chooses where the durable snapshot lives.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const base = String.fromEnvironment('TERN_API', defaultValue: 'http://127.0.0.1:8787');
  final dir = Platform.environment['TERN_STATE_DIR'] ?? '${Directory.systemTemp.path}${Platform.pathSeparator}ternswap';
  final controller = TernController(
    api: ApiClient(baseUri: Uri.parse(base)),
    store: StateStore(File('$dir${Platform.pathSeparator}state.json')),
  );
  await controller.init();
  runApp(TernApp(controller: controller));
}
