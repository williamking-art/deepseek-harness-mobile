import 'dart:async';

import 'package:flutter/widgets.dart';

/// 仅刷新可见的用时标签。恢复时读一次真实时间，不补跑后台错过的每一秒。
/// 见 .agents/notes/implemented/2026-12-18-mobile-lifecycle.md
class VisibleSecondTimer with WidgetsBindingObserver {
  VisibleSecondTimer(this._refresh) {
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    if (_visible(binding.lifecycleState)) _start();
  }

  final VoidCallback _refresh;
  Timer? _timer;

  // inactive 时页面仍可能可见。网络连接的前后台判定独立于这只界面时钟。
  bool _visible(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  void _start() {
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_visible(state)) {
      _timer?.cancel();
      _timer = null;
    } else if (_timer == null) {
      _start();
      _refresh();
    }
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
  }
}
