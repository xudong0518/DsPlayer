import 'package:ds_player/services/infra/storage_permission.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_env.dart';

/// 冷启动兜底引导「所有文件访问」的契约（lib/services/infra/
/// storage_permission.dart `promptOnStartup`）：非 Android 平台零动作（不碰
/// 权限通道），每进程只尝试一次（复用同一 Future，守卫不重入）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestEnv);

  const ch = MethodChannel('com.dsplayer/py_plugin');

  test('非 Android：不发权限检查/请求，直接完成', () async {
    final binding = TestDefaultBinaryMessengerBinding.instance;
    final calls = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, null),
    );

    await StoragePermission.promptOnStartup();
    // 本机（Windows）跑测试：Android 专属引导不得触碰平台通道
    expect(calls, isEmpty, reason: '非 Android 平台不应发起权限检查/请求');
  });

  test('每进程只尝试一次：重复调用复用首次 Future', () async {
    final first = StoragePermission.promptOnStartup();
    final second = StoragePermission.promptOnStartup();
    expect(identical(first, second), isTrue, reason: '守卫须复用一次性 Future，不重入');
    await first;
  });
}
