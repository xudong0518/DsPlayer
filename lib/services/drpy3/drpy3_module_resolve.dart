/// dr3 本地模块 import 解析（1.4.5 对齐项 4 前置）。
///
/// 允许：`./x.js`、`../x.js`（相对源目录）、`assets://js/lib/x.js`
/// （剥前缀落源目录相对路径）。禁止：网络 import（http/https）、绝对
/// 路径、其他协议——命中直接抛错明示，不静默降级空模块。
/// 纯函数层，宿主 evalModule 预扫描递归注册与 loader normalizeName 共用
/// 同一归一口径，保证注册键与引擎请求名一致。
abstract final class Drpy3ModuleResolve {
  static final _importRe = RegExp(
    r'''(?:from\s*|import\s*\(\s*|import\s+)['"]([^'"]+)['"]''',
  );

  /// 扫描源码中的静态/动态 import 说明符（去重保序）。
  /// 先剥注释：模块头注释里的用法示例 `import ... from './lib/x.js'`
  /// 不是真依赖——netdisk.js 注释示例被当依赖递归归一成
  /// lib/lib/netdisk.js 必 miss，evalModule 恒报未注册（真机实锤）。
  static List<String> scanImports(String code) {
    final stripped = stripComments(code);
    final seen = <String>{};
    return [
      for (final m in _importRe.allMatches(stripped))
        if (seen.add(m.group(1)!)) m.group(1)!,
    ];
  }

  /// 剥块/行注释（保留字符串字面量原样，避免误删 URL 里的 //）。
  static String stripComments(String code) {
    final out = StringBuffer();
    var i = 0;
    String? quote;
    while (i < code.length) {
      final c = code[i];
      if (quote != null) {
        out.write(c);
        if (c == r'\' && i + 1 < code.length) {
          out.write(code[i + 1]);
          i += 2;
          continue;
        }
        if (c == quote) quote = null;
        i++;
        continue;
      }
      if (c == "'" || c == '"' || c == '`') {
        quote = c;
        out.write(c);
        i++;
        continue;
      }
      if (c == '/' && i + 1 < code.length && code[i + 1] == '*') {
        final end = code.indexOf('*/', i + 2);
        i = end < 0 ? code.length : end + 2;
        out.write(' ');
        continue;
      }
      if (c == '/' && i + 1 < code.length && code[i + 1] == '/') {
        final end = code.indexOf('\n', i + 2);
        i = end < 0 ? code.length : end;
        continue;
      }
      out.write(c);
      i++;
    }
    return out.toString();
  }

  static bool isLocalSpec(String spec) =>
      spec.startsWith('./') ||
      spec.startsWith('../') ||
      spec.startsWith('assets://');

  /// 说明符 → 归一模块名（相对源目录的 posix 路径）。
  /// [baseModule] 为导入方模块名（根源为 drpy3_src_N，子模块为其归一名）。
  /// 非本地说明符返回 null（调用方决定报错口径）。
  static String? normalize(String baseModule, String spec) {
    var s = spec.trim();
    if (s.startsWith('assets://')) {
      s = s.substring('assets://'.length);
      while (s.startsWith('/')) {
        s = s.substring(1);
      }
      if (s.startsWith('js/lib/')) s = s.substring('js/lib/'.length);
      return s.isEmpty ? null : _clean(s);
    }
    if (!s.startsWith('./') && !s.startsWith('../')) return null;
    final baseDir = baseModule.contains('/')
        ? baseModule.substring(0, baseModule.lastIndexOf('/'))
        : '';
    return _clean(baseDir.isEmpty ? s : '$baseDir/$s');
  }

  /// posix 路径清理：折叠 ./ 与 ../；越过根部保留前导 ../（源目录上一级
  /// 合法，宿主 loadAsset 侧再做逃逸守卫）。
  static String _clean(String path) {
    final out = <String>[];
    for (final seg in path.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (out.isNotEmpty && out.last != '..') {
          out.removeLast();
        } else {
          out.add('..');
        }
      } else {
        out.add(seg);
      }
    }
    return out.join('/');
  }

  /// 禁止形态判定（网络/绝对/其他协议），返回原因或 null。
  static String? forbiddenReason(String spec) {
    final s = spec.trim();
    if (isLocalSpec(s)) return null;
    if (s.startsWith('http://') || s.startsWith('https://')) {
      return 'dr3 禁止网络 import：$spec（请把模块放源目录本地引用）';
    }
    if (s.startsWith('/') || RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(s)) {
      return 'dr3 禁止绝对路径 import：$spec';
    }
    return null; // 裸说明符（如 drpy3 内置）交引擎/bundle 既有机制
  }
}
