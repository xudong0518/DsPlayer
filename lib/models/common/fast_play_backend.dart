/// 极速播放后端（2026-12-24）：内置应用代理（默认）或外部 Go mediaProxy 服务。
enum FastPlayBackend {
  builtin('builtin', '内置'),
  external('external', '外部 Go');

  const FastPlayBackend(this.storageValue, this.label);

  final String storageValue;
  final String label;

  /// 宽容解析：历史/异常值回落内置（默认后端）
  static FastPlayBackend parse(Object? raw) {
    final s = raw?.toString().trim().toLowerCase();
    if (s == 'external' || s == 'go' || s == '1' || s == 'mediaproxy') {
      return FastPlayBackend.external;
    }
    return FastPlayBackend.builtin;
  }
}

/// 播放面板三档选择（对齐 1.4.1）：普通 / 极速(内置) / 极速(外部 Go)。
/// 面板内切换只对本次播放生效，不写全局 Pref；全局口径仍是
/// Pref.fastPlay 开关 + Pref.fastPlayBackend 后端两件套。
enum FastPlayMode {
  normal('普通'),
  builtin('极速(内置)'),
  external('极速(外部 Go)');

  const FastPlayMode(this.label);

  final String label;

  /// 全局设置推导的默认档：关=普通，开=按全局后端
  static FastPlayMode fromGlobal({
    required bool enabled,
    required FastPlayBackend backend,
  }) {
    if (!enabled) return FastPlayMode.normal;
    return backend == FastPlayBackend.external
        ? FastPlayMode.external
        : FastPlayMode.builtin;
  }

  bool get enabled => this != FastPlayMode.normal;

  FastPlayBackend get backend => this == FastPlayMode.external
      ? FastPlayBackend.external
      : FastPlayBackend.builtin;
}
