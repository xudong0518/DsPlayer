import 'dart:io';

import 'package:ds_player/services/py_plugin/py_source_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_env.dart';

/// 内置 py 源释放契约（2026-12-21「不再随包集成源」+ 2026-12-22「不自动清除源」）：
/// ①builtinSources 必须为空——源改为按需下载/自行导入；
/// ②removedBuiltinFiles 仅作历史档案（与内置清单不相交）；
/// ③seedBuiltinSources **不得删除任何既有文件**——打开软件不能清掉用户的源。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('内置源清单', () {
    test('不再随包集成任何 py 源，资产目录也不留旧源', () {
      expect(PySourceStore.builtinSources, isEmpty);
      final repoRoot = _findRepoRoot();
      expect(repoRoot, isNotNull, reason: '未能定位仓库根（pubspec.yaml）');
      final dir = Directory('$repoRoot/assets/py');
      if (dir.existsSync()) {
        expect(dir.listSync().whereType<File>(), isEmpty,
            reason: 'assets/py 仍有文件，会被重新打包成内置源');
      }
    });

    test('历史下架清单仍完整（仅档案），且不与内置清单相交', () {
      const legacy = <String>{
        '37电影网.py',
        '51短剧.py',
        '6080新视觉.py',
        '66大片网.py',
        'abts.py',
        'fofo影院.py',
        'libvio.py',
        '七味.py',
        '千千音乐.py',
        '喜福短剧.py',
        '搜狐.py',
        '搜剧ai.py',
        '无极电影.py',
        '酷我音乐.py',
        '飞牛影视.py',
        '袋鼠影视.py',
        '蚕驰短剧.py',
        '蝶卡影视.py',
        '麦田影院.py',
        '红果短剧.py',
      };
      expect(PySourceStore.removedBuiltinFiles.toSet(), legacy);
      expect(
        PySourceStore.removedBuiltinFiles.where(
          PySourceStore.builtinSources.containsKey,
        ),
        isEmpty,
        reason: '同一文件不能既下架又随包',
      );
    });
  });

  group('seedBuiltinSources 不删源语义', () {
    late String localDir;

    setUp(() async {
      await initTestEnv(); // 注入 appSupportDirPath（localDirPath 的基）
      localDir = PySourceStore.localDirPath;
      final d = Directory(localDir);
      if (d.existsSync()) d.deleteSync(recursive: true);
    });

    test('启动释放不得删除任何既有源（历史内置源与用户源都要留）', () async {
      final dir = Directory(localDir)..createSync(recursive: true);
      // 历史内置源文件名（曾在下架清单里）与用户自建源混放
      final kept = <File>[
        for (final name in PySourceStore.removedBuiltinFiles)
          File('${dir.path}/$name')
            ..writeAsStringSync('# 历史内置源\n', flush: true),
        File('${dir.path}/我的源.py')..writeAsStringSync('# 用户自建源\n', flush: true),
      ];

      await PySourceStore.seedBuiltinSources();

      for (final f in kept) {
        expect(f.existsSync(), isTrue, reason: '${f.path} 被启动清理误删');
      }
    });
  });
}

/// 从当前工作目录向上找仓库根（flutter test 的 CWD 是包根，兜底仍上行）。
String? _findRepoRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    if (File('${dir.path}/pubspec.yaml').existsSync()) return dir.path;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}