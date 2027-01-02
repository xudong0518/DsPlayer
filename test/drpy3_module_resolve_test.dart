import 'package:ds_player/services/drpy3/drpy3_module_resolve.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('scanImports', () {
    test('静态/动态/副作用 import 全扫且去重', () {
      const code = """
import a from './lib/a.js';
import './lib/b.js';
export { x } from '../c.js';
const m = await import('./lib/a.js');
""";
      expect(Drpy3ModuleResolve.scanImports(code),
          ['./lib/a.js', './lib/b.js', '../c.js']);
    });
  });
  group('normalize', () {
    test('根源相对与子模块相对归一一致', () {
      expect(Drpy3ModuleResolve.normalize('drpy3_src_0', './lib/netdisk.js'),
          'lib/netdisk.js');
      expect(Drpy3ModuleResolve.normalize('lib/a.js', './b.js'), 'lib/b.js');
      expect(Drpy3ModuleResolve.normalize('lib/a.js', '../c.js'), 'c.js');
      expect(
          Drpy3ModuleResolve.normalize('drpy3_src_0', 'assets://js/lib/x.js'),
          'x.js');
    });
    test('裸说明符不归一', () {
      expect(Drpy3ModuleResolve.normalize('drpy3_src_0', 'drpy3'), isNull);
    });
  });
  group('forbiddenReason', () {
    test('网络与绝对路径拒绝，本地放行', () {
      expect(Drpy3ModuleResolve.forbiddenReason('https://a.b/x.js'),
          contains('禁止网络'));
      expect(Drpy3ModuleResolve.forbiddenReason('/etc/x.js'),
          contains('禁止绝对路径'));
      expect(Drpy3ModuleResolve.forbiddenReason('./x.js'), isNull);
      expect(Drpy3ModuleResolve.forbiddenReason('assets://js/lib/x.js'),
          isNull);
    });
  });
}
