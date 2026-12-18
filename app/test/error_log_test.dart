/// 报错日志缓冲区、脱敏规则、本地持久化、自动上传与设置页诊断弹窗测试。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_mobile/core/connection.dart';
import 'package:dsh_mobile/core/error_log.dart';
import 'package:dsh_mobile/core/job.dart';
import 'package:dsh_mobile/core/sync_client.dart';
import 'package:dsh_mobile/data/app_model.dart';
import 'package:dsh_mobile/model/theme_mode.dart';
import 'package:dsh_mobile/platform/error_log_store.dart';
import 'package:dsh_mobile/platform/error_reporter.dart';
import 'package:dsh_mobile/theme/dsh_theme.dart';
import 'package:dsh_mobile/ui/settings_page.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_sync_client.dart';

class _DiagTestClient extends FakeSyncClient {
  final _states = StreamController<ConnectionState>.broadcast();

  @override
  ConnectionState get state => ConnectionState.serving;

  @override
  Stream<ConnectionState> get connection => _states.stream;

  @override
  Future<void> start() async {}

  @override
  Future<void> reconnect() => start();

  @override
  Future<void> setAppState(AppState state) async {}

  @override
  Future<void> close() async {
    await _states.close();
  }

  @override
  Stream<JobFrame> get jobUpdates => const Stream<JobFrame>.empty();

  @override
  Future<void> unsubscribe(String sid) async {}

  @override
  Stream<SessionDelta> sessionUpdates(String sid) => const Stream.empty();

  @override
  Future<T> call<T>(
    String method,
    Map<String, Object?> params, {
    String? requestId,
  }) async {
    if (method == 'usage.summary') {
      return <String, Object?>{
            'sessions': 0,
            'grandTotalTokens': 0,
            'bySession': const <Object?>[],
          }
          as T;
    }
    throw UnimplementedError('未预期的 RPC: $method');
  }
}

void main() {
  test('redactSecrets 对 token、Bearer、URL 参数与 64 位以上密钥做脱敏', () {
    final hex64 = '0123456789abcdef' * 4;
    final raw =
        '{"deviceToken":"secret-dev-123","refreshToken":"ref-456"} '
        'https://relay.example/ws?token=qtok-1&secret=qsec-2&password=qp '
        'deviceToken=plain-tok clientSecret: cs-xyz '
        'Authorization: Bearer topSecretJwt.abc.xyz '
        'key=$hex64';

    final clean = redactSecrets(raw);

    expect(clean, contains('"deviceToken":"***"'));
    expect(clean, contains('"refreshToken":"***"'));
    expect(clean, isNot(contains('secret-dev-123')));
    expect(clean, isNot(contains('ref-456')));
    expect(clean, contains('?token=***'));
    expect(clean, contains('&secret=***'));
    expect(clean, contains('&password=***'));
    expect(clean, isNot(contains('qtok-1')));
    expect(clean, isNot(contains('qsec-2')));
    expect(clean, contains('deviceToken=***'));
    expect(clean, contains('clientSecret: ***'));
    expect(clean, isNot(contains('plain-tok')));
    expect(clean, isNot(contains('cs-xyz')));
    expect(clean, contains('Bearer ***'));
    expect(clean, isNot(contains('topSecretJwt.abc.xyz')));
    expect(clean, contains('012345…cdef'));
    expect(clean, isNot(contains(hex64)));
  });

  test('ErrorLog 支持脱敏、5 秒内去重、环形上限、上传标记与文本报告导出', () {
    final log = ErrorLog(maxEntries: 3);

    final first = log.record(
      category: 'rpc',
      message: '请求失败 Authorization: Bearer secret123',
      detail: '{"token":"tok-abc"}',
      nowMs: 1000,
    );
    expect(first.count, 1);
    expect(first.message, '请求失败 Authorization: Bearer ***');
    expect(first.detail, '{"token":"***"}');

    // 5 秒内同类同消息合并计数并重置 uploaded
    log.markUploaded(<String>[first.id]);
    expect(log.pendingUpload, isEmpty);

    final deduped = log.record(
      category: 'rpc',
      message: '请求失败 Authorization: Bearer secret999',
      nowMs: 4000,
    );
    expect(deduped.id, first.id);
    expect(deduped.count, 2);
    expect(log.pendingUpload, hasLength(1));

    // 超过 5 秒不再合并
    log.record(category: 'rpc', message: '请求失败 Authorization: Bearer x', nowMs: 10000);
    log.record(category: 'ui', message: '错误 A', nowMs: 11000);
    log.record(category: 'wire', message: '错误 B', nowMs: 12000);

    // 环形缓冲区只保留最近 3 条
    expect(log.length, 3);
    expect(log.entries.map((e) => e.category).toList(), <String>['rpc', 'ui', 'wire']);

    final report = log.formatTextReport(
      appVersion: '0.2.12',
      dshVersion: '0.2.9',
      connectionState: 'serving',
      connectionDiagnosis: 'token="abc" Bearer mysecret',
      wireBadCount: 2,
    );
    expect(report, contains('App 版本: 0.2.12'));
    expect(report, contains('电脑侧 DSH 版本: 0.2.9'));
    expect(report, contains('协议解析错误累计: 2'));
    expect(report, contains('Bearer ***'));
    expect(report, isNot(contains('mysecret')));
    // 倒序输出，最新条目在前
    expect(report.indexOf('错误 B'), lessThan(report.indexOf('错误 A')));

    log.clear();
    expect(log.isEmpty, isTrue);

    // 交替多端点 conn 日志在 60 秒窗口内可跨条合并计数并保持升序
    log.record(category: 'conn', message: '端点 A 超时', nowMs: 100000);
    log.record(category: 'conn', message: '端点 B 超时', nowMs: 105000);
    final mergedConn = log.record(
      category: 'conn',
      message: '端点 A 超时',
      nowMs: 120000,
    );
    expect(mergedConn.count, 2);
    expect(log.length, 2);
    expect(log.entries.map((e) => e.message).toList(), <String>[
      '端点 B 超时',
      '端点 A 超时',
    ]);
  });

  test('ErrorLogStore 可在沙箱目录保存、读取并清空 JSON 日志', () async {
    final dir = Directory.systemTemp.createTempSync('dsh_errlog_store_');
    addTearDown(() async {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    });

    final store = ErrorLogStore(directory: dir.path);
    final log = ErrorLog();
    final e = log.record(
      category: 'flutter',
      message: 'Null check operator used on a null value',
      detail: 'line 42',
      nowMs: 1700000000000,
    );
    log.markUploaded(<String>[e.id]);

    await store.save(log);
    final loaded = await store.load();
    expect(loaded, hasLength(1));
    expect(loaded.single.id, e.id);
    expect(loaded.single.category, 'flutter');
    expect(loaded.single.detail, 'line 42');
    expect(loaded.single.uploaded, isTrue);

    await store.clear();
    expect(await store.load(), isEmpty);
  });

  test('ErrorReporter 支持防抖自动上传、失败保留待传、手动全量重传与清空', () async {
    final dir = Directory.systemTemp.createTempSync('dsh_errlog_rep_');
    final requests = <Map<String, Object?>>[];
    var nextStatus = 200;

    final client = MockClient((request) async {
      expect(request.url.toString(), 'https://example.invalid/report/tok');
      expect(request.headers['content-type'], contains('application/json'));
      requests.add(jsonDecode(request.body) as Map<String, Object?>);
      return http.Response('{"ok":true}', nextStatus);
    });

    final store = ErrorLogStore(directory: dir.path);
    final log = ErrorLog();
    final reporter = ErrorReporter(
      log: log,
      store: store,
      httpClient: client,
      reportUrl: 'https://example.invalid/report/tok',
    );
    reporter.dshVersionOf = () => '0.2.9';
    reporter.connectionStateOf = () => 'serving';
    reporter.connectionDiagnosisOf = () => 'ok';
    addTearDown(() async {
      reporter.dispose();
      await store.save(log);
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    });

    await reporter.init();
    expect(reporter.autoUploadConfigured, isTrue);

    // 1. 记录报错 → 2 秒防抖后自动上传
    log.record(category: 'dart', message: '未捕获异步异常', nowMs: 1000);
    await Future<void>.delayed(const Duration(milliseconds: 2300));

    expect(requests, hasLength(1));
    expect(requests.single['dshVersion'], '0.2.9');
    expect(requests.single['connectionState'], 'serving');
    expect((requests.single['entries'] as List<Object?>), hasLength(1));
    expect(log.pendingUpload, isEmpty);
    expect(reporter.lastUploadedAtMs, isNotNull);
    expect(reporter.lastUploadError, isNull);

    // 2. 上传失败返回 false 且保留 pendingUpload
    nextStatus = 502;
    log.record(category: 'wire', message: '损坏帧', nowMs: 10000);
    final okFail = await reporter.uploadPending();
    expect(okFail, isFalse);
    expect(reporter.lastUploadError, 'HTTP 502');
    expect(log.pendingUpload, hasLength(1));

    // 3. 恢复后手动全量重传（包含历史已上传和待传条目）
    nextStatus = 200;
    final okForce = await reporter.uploadPending(forceAll: true);
    expect(okForce, isTrue);
    expect(log.pendingUpload, isEmpty);
    expect((requests.last['entries'] as List<Object?>), hasLength(2));

    // 4. 清空日志与本地文件
    await reporter.clear();
    expect(log.isEmpty, isTrue);
    expect(await store.load(), isEmpty);
  });

  testWidgets('设置页诊断与报错日志入口可打开弹窗并触发上传和清空', (tester) async {
    final client = _DiagTestClient();
    final app = AppModel(client: client);
    addTearDown(app.dispose);
    await app.start();

    final log = ErrorLog()
      ..record(
        category: 'update',
        message: '检查更新失败: SocketException',
        detail: 'stack line 1',
        nowMs: 1700000000000,
      );

    var uploadedCount = 0;
    var clearedCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.dark(),
        home: SettingsPage(
          app: app,
          theme: ThemeController(),
          onThemeMode: (_) async {},
          onTransparency: (_) async {},
          hasWallpaper: false,
          onPickWallpaper: () async {},
          onClearWallpaper: () async {},
          errorLog: log,
          autoUploadEnabled: true,
          lastUploadedAtMs: () => DateTime(2026, 12, 17, 9, 8, 7).millisecondsSinceEpoch,
          lastUploadError: () => 'HTTP 502',
          onUploadErrorLog: () async {
            uploadedCount += 1;
            log.markUploaded(log.entries.map((e) => e.id));
            return true;
          },
          onClearErrorLog: () async {
            clearedCount += 1;
            log.clear();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('诊断与报错日志'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('诊断与报错日志'), findsOneWidget);
    expect(find.text('1 条记录'), findsOneWidget);

    await tester.tap(find.text('诊断与报错日志'));
    await tester.pumpAndSettle();

    expect(find.text('最近上传 09:08:07（待传 1 条） · 协议异常 0'), findsOneWidget);
    expect(find.text('最近上报失败：HTTP 502'), findsOneWidget);
    expect(find.text('复制报告'), findsOneWidget);
    expect(find.text('立即上传'), findsOneWidget);
    expect(find.text('清空'), findsOneWidget);
    expect(find.text('检查更新失败: SocketException'), findsOneWidget);

    await tester.tap(find.text('立即上传'));
    await tester.pumpAndSettle();
    expect(uploadedCount, 1);

    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(clearedCount, 1);
    expect(find.text('暂无异常或报错记录'), findsOneWidget);
  });
}
