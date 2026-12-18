/// 应用诊断与报错环形缓冲区（纯 Dart，零 Flutter / 平台依赖）。
library;

import 'dart:convert';

/// 脱敏规则：把可能出现在异常/报错文本里的长期凭据、令牌或密钥打码。
String redactSecrets(String input) {
  var out = input;
  // JSON 字段型凭据
  out = out.replaceAllMapped(
    RegExp(
      r'("(?:deviceToken|refreshToken|masterSeedHex|secret|token|authorization)"\s*:\s*")([^"]*)(")',
      caseSensitive: false,
    ),
    (m) => '${m[1]}***${m[3]}',
  );
  // URL 查询参数中的凭据 / 密钥
  out = out.replaceAllMapped(
    RegExp(
      r'([?&](?:deviceToken|refreshToken|masterSeedHex|secret|token|key|password|auth)=)([^&#\s]+)',
      caseSensitive: false,
    ),
    (m) => '${m[1]}***',
  );
  // 非 JSON 的结构化字段日志（如 Dart toString / k=v）
  out = out.replaceAllMapped(
    RegExp(
      r'\b((?:deviceToken|refreshToken|masterSeedHex|clientSecret)\s*[:=]\s*)([^\s,}\]]+)',
      caseSensitive: false,
    ),
    (m) => '${m[1]}***',
  );
  // Bearer token
  out = out.replaceAllMapped(
    RegExp(r'\bBearer\s+[A-Za-z0-9._\-]+', caseSensitive: false),
    (_) => 'Bearer ***',
  );
  // 长 hex 私钥/签名串（64+ hex）保留前6后4位
  out = out.replaceAllMapped(
    RegExp(r'\b[0-9a-fA-F]{64,}\b'),
    (m) {
      final raw = m[0]!;
      return '${raw.substring(0, 6)}…${raw.substring(raw.length - 4)}';
    },
  );
  return out;
}

/// 单条诊断/报错记录。
class ErrorLogEntry {
  const ErrorLogEntry({
    required this.id,
    required this.timestampMs,
    required this.category,
    required this.message,
    this.detail = '',
    this.count = 1,
    this.uploaded = false,
  });

  final String id;
  final int timestampMs;
  final String category;
  final String message;
  final String detail;
  final int count;
  final bool uploaded;

  ErrorLogEntry copyWith({
    int? timestampMs,
    int? count,
    bool? uploaded,
  }) => ErrorLogEntry(
    id: id,
    timestampMs: timestampMs ?? this.timestampMs,
    category: category,
    message: message,
    detail: detail,
    count: count ?? this.count,
    uploaded: uploaded ?? this.uploaded,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'ts': timestampMs,
    'cat': category,
    'msg': message,
    if (detail.isNotEmpty) 'detail': detail,
    if (count > 1) 'count': count,
    if (uploaded) 'uploaded': true,
  };

  static ErrorLogEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final ts = raw['ts'];
    final cat = raw['cat'];
    final msg = raw['msg'];
    if (id is! String || ts is! num || cat is! String || msg is! String) {
      return null;
    }
    final detail = raw['detail'];
    final count = raw['count'];
    return ErrorLogEntry(
      id: id,
      timestampMs: ts.toInt(),
      category: cat,
      message: msg,
      detail: detail is String ? detail : '',
      count: count is num && count.toInt() > 0 ? count.toInt() : 1,
      uploaded: raw['uploaded'] == true,
    );
  }
}

/// 内存诊断环形日志（最多保留 [maxEntries] 条，支持去重与导出）。
class ErrorLog {
  ErrorLog({this.maxEntries = 200});

  final int maxEntries;
  final List<ErrorLogEntry> _entries = <ErrorLogEntry>[];
  final List<void Function()> _listeners = <void Function()>[];
  int _seq = 0;

  /// 按时间升序的只读快照。
  List<ErrorLogEntry> get entries => List<ErrorLogEntry>.unmodifiable(_entries);

  /// 还没上传过的条目。
  List<ErrorLogEntry> get pendingUpload =>
      _entries.where((e) => !e.uploaded).toList(growable: false);

  int get length => _entries.length;
  bool get isEmpty => _entries.isEmpty;

  void addListener(void Function() listener) => _listeners.add(listener);
  void removeListener(void Function() listener) => _listeners.remove(listener);

  void _notify() {
    for (final listener in List<void Function()>.from(_listeners)) {
      listener();
    }
  }

  /// 初始化加载持久化条目（不重复触发通知风暴，仅合并到开头）。
  void seed(List<ErrorLogEntry> saved) {
    if (saved.isEmpty) return;
    final existingIds = {for (final e in _entries) e.id};
    final merged = <ErrorLogEntry>[
      for (final e in saved)
        if (!existingIds.contains(e.id)) e,
      ..._entries,
    ];
    merged.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    if (merged.length > maxEntries) {
      merged.removeRange(0, merged.length - maxEntries);
    }
    _entries
      ..clear()
      ..addAll(merged);
    _notify();
  }

  /// 记一条错误/诊断日志（短时间内完全相同的 category+message 会合并计数）。
  ErrorLogEntry record({
    required String category,
    required String message,
    String? detail,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final cleanMsg = redactSecrets(message.trim());
    final rawDetail = (detail ?? '').trim();
    final clippedDetail = rawDetail.length > 4000
        ? '${rawDetail.substring(0, 4000)}\n...(已截断)'
        : rawDetail;
    final cleanDetail = redactSecrets(clippedDetail);

    final dedupeWindowMs = category == 'conn' ? 60000 : 5000;
    final lowerBound = _entries.length > 10 ? _entries.length - 10 : 0;
    for (var i = _entries.length - 1; i >= lowerBound; i--) {
      final existing = _entries[i];
      if (existing.category == category &&
          existing.message == cleanMsg &&
          (ts - existing.timestampMs).abs() <= dedupeWindowMs) {
        final updated = existing.copyWith(
          timestampMs: ts,
          count: existing.count + 1,
          uploaded: false,
        );
        if (i == _entries.length - 1) {
          _entries[i] = updated;
        } else {
          _entries.removeAt(i);
          _entries.add(updated);
        }
        _notify();
        return updated;
      }
    }

    _seq += 1;
    final entry = ErrorLogEntry(
      id: '$ts-$_seq',
      timestampMs: ts,
      category: category,
      message: cleanMsg,
      detail: cleanDetail,
    );
    _entries.add(entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(0, _entries.length - maxEntries);
    }
    _notify();
    return entry;
  }

  /// 标记一批记录已完成上传。
  void markUploaded(Iterable<String> ids) {
    final set = ids.toSet();
    if (set.isEmpty) return;
    var changed = false;
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (!e.uploaded && set.contains(e.id)) {
        _entries[i] = e.copyWith(uploaded: true);
        changed = true;
      }
    }
    if (changed) _notify();
  }

  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    _notify();
  }

  String encodeJsonList() =>
      jsonEncode([for (final e in _entries) e.toJson()]);

  static List<ErrorLogEntry> decodeJsonList(String raw) {
    try {
      final parsed = jsonDecode(raw);
      if (parsed is! List) return const <ErrorLogEntry>[];
      return parsed
          .map(ErrorLogEntry.fromJson)
          .whereType<ErrorLogEntry>()
          .toList(growable: false);
    } catch (_) {
      return const <ErrorLogEntry>[];
    }
  }

  /// 生成便于用户复制发送的文本诊断报告。
  String formatTextReport({
    required String appVersion,
    String? dshVersion,
    String? connectionState,
    String? connectionDiagnosis,
    int wireBadCount = 0,
  }) {
    final buf = StringBuffer()
      ..writeln('=== DSH Mobile 诊断报告 ===')
      ..writeln('导出时间: ${DateTime.now().toIso8601String()}')
      ..writeln('App 版本: $appVersion')
      ..writeln('电脑侧 DSH 版本: ${dshVersion ?? '未读到'}')
      ..writeln('连接状态: ${connectionState ?? '未知'}')
      ..writeln('协议解析错误累计: $wireBadCount');
    if (connectionDiagnosis != null && connectionDiagnosis.isNotEmpty) {
      buf.writeln('连接诊断: ${redactSecrets(connectionDiagnosis)}');
    }
    buf.writeln('日志条数: ${_entries.length}');
    buf.writeln();
    for (final e in _entries.reversed) {
      final time = DateTime.fromMillisecondsSinceEpoch(e.timestampMs).toIso8601String();
      final repeat = e.count > 1 ? ' (×${e.count})' : '';
      buf.writeln('[$time] [${e.category}]$repeat ${e.message}');
      if (e.detail.isNotEmpty) {
        buf.writeln(e.detail);
      }
      buf.writeln('---');
    }
    return buf.toString();
  }
}
