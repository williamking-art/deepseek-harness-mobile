/// 报错与诊断日志协调器：负责本地持久化 + 后台自动防抖上传。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/app_update.dart';
import '../core/error_log.dart';
import '../wire/reading.dart';
import 'error_log_store.dart';

/// 可选的报错自动上传地址（通过 `--dart-define=APP_REPORT_URL=...` 在构建期注入）。
const String kAppReportUrl = String.fromEnvironment(
  'APP_REPORT_URL',
  defaultValue: '',
);

class ErrorReporter {
  ErrorReporter({
    required this.log,
    ErrorLogStore? store,
    http.Client? httpClient,
    String? reportUrl,
  }) : _store = store ?? ErrorLogStore(),
       _http = httpClient,
       _reportUrl = reportUrl ?? kAppReportUrl {
    log.addListener(_onLogChanged);
  }

  final ErrorLog log;
  final ErrorLogStore _store;
  final http.Client? _http;
  final String _reportUrl;

  Timer? _uploadDebounce;
  bool _uploading = false;
  int? _lastUploadedAtMs;
  int? _lastFailedUploadAtMs;
  String? _lastUploadError;
  String? Function()? dshVersionOf;
  String? Function()? connectionStateOf;
  String? Function()? connectionDiagnosisOf;

  bool get autoUploadConfigured => _reportUrl.isNotEmpty;
  int? get lastUploadedAtMs => _lastUploadedAtMs;
  String? get lastUploadError => _lastUploadError;
  bool get uploading => _uploading;

  Future<void> init() async {
    final saved = await _store.load();
    log.seed(saved);
    if (log.pendingUpload.isNotEmpty && autoUploadConfigured) {
      _scheduleUpload();
    }
  }

  void _onLogChanged() {
    unawaited(_store.save(log));
    if (autoUploadConfigured && log.pendingUpload.isNotEmpty) {
      _scheduleUpload();
    }
  }

  void _scheduleUpload() {
    _uploadDebounce?.cancel();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final inFailureCooldown =
        _lastFailedUploadAtMs != null && (nowMs - _lastFailedUploadAtMs!) < 30000;
    final delay = inFailureCooldown
        ? const Duration(seconds: 30)
        : const Duration(seconds: 2);
    _uploadDebounce = Timer(delay, () {
      unawaited(uploadPending());
    });
  }

  /// 上传尚未上报过的记录（自动上传和手动触发共用此逻辑）。
  Future<bool> uploadPending({bool forceAll = false}) async {
    if (_reportUrl.isEmpty) return false;
    if (_uploading) return false;
    final batch = forceAll ? log.entries : log.pendingUpload;
    if (batch.isEmpty) return true;

    _uploading = true;
    final owned = _http == null;
    final client = _http ?? http.Client();
    try {
      final payload = <String, Object?>{
        'sentAt': DateTime.now().toIso8601String(),
        'appVersion': kAppVersion,
        'platform': kIsWeb ? 'web' : Platform.operatingSystem,
        'osVersion': kIsWeb ? '' : Platform.operatingSystemVersion,
        'dshVersion': dshVersionOf?.call(),
        'connectionState': connectionStateOf?.call(),
        'connectionDiagnosis': connectionDiagnosisOf?.call(),
        'wireBadCount': WireDiagnostics.badCount,
        'entries': [for (final e in batch) e.toJson()],
      };
      final resp = await client
          .post(
            Uri.parse(_reportUrl),
            headers: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
              'user-agent': 'dsh-mobile-app',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        log.markUploaded(batch.map((e) => e.id));
        _lastUploadedAtMs = DateTime.now().millisecondsSinceEpoch;
        _lastFailedUploadAtMs = null;
        _lastUploadError = null;
        return true;
      }
      _lastFailedUploadAtMs = DateTime.now().millisecondsSinceEpoch;
      _lastUploadError = 'HTTP ${resp.statusCode}';
      return false;
    } catch (error) {
      _lastFailedUploadAtMs = DateTime.now().millisecondsSinceEpoch;
      _lastUploadError = redactSecrets('$error');
      return false;
    } finally {
      _uploading = false;
      if (owned) client.close();
    }
  }

  Future<void> clear() async {
    _uploadDebounce?.cancel();
    _lastFailedUploadAtMs = null;
    log.clear();
    await _store.clear();
  }

  void dispose() {
    _uploadDebounce?.cancel();
    log.removeListener(_onLogChanged);
  }
}
