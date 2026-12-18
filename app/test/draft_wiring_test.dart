/// 草稿的接线（机制在 `ui_state_test.dart`）。
///
/// 这里锁三件事：
/// 1. **重启/重建页面后草稿还在**（用户原话："关一次抽屉/重启不能丢"）；
/// 2. **恢复不弹键盘** —— 设 `controller.text` 不请求焦点，
///    否则会违反 `docs/subsystems/input-focus.md`（SDK：`editable_text.dart:4752-4753`）；
/// 3. **草稿按会话**：切到别的会话是空白，切回来还是原来那段。
///
/// Note: 设计见 `.agents/notes/proposed/2026-10-27-ui-state-design.md` §3。
library;

import 'dart:async';

import 'package:dsh_mobile/core/connection.dart' as conn;
import 'package:dsh_mobile/core/errors.dart';
import 'package:dsh_mobile/core/job.dart';
import 'package:dsh_mobile/core/sync_client.dart';
import 'package:dsh_mobile/data/app_model.dart';
import 'package:dsh_mobile/data/store.dart';
import 'package:dsh_mobile/model/chat_item.dart' show MessageItem;
import 'package:dsh_mobile/theme/dsh_icons.dart';
import 'package:dsh_mobile/theme/dsh_theme.dart';
import 'package:dsh_mobile/ui/chat_page.dart';
import 'package:dsh_mobile/ui/dsh_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_sync_client.dart';
import 'widget_test.dart' show FakeClient;

class _Prefs implements PreferenceStore {
  final Map<String, String> values = <String, String>{};
  Completer<String?>? slowRead;

  @override
  Future<String?> read(String key) async {
    if (key == 'host.session_draft.s2' && slowRead != null) {
      return slowRead!.future;
    }
    return values[key];
  }

  @override
  Future<Map<String, String>> readAll(String prefix) async => {
    for (final e in values.entries)
      if (e.key == prefix || e.key.startsWith(prefix)) e.key: e.value,
  };

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String prefix, {bool includePrefixed = true}) async =>
      values.removeWhere(
        (k, _) => k == prefix || (includePrefixed && k.startsWith(prefix)),
      );
}

class _DelayedSend extends FakeClient {
  final response = Completer<Object?>();
  final prompts = <Map<String, Object?>>[];

  @override
  Future<T> call<T>(
    String method,
    Map<String, Object?> params, {
    String? requestId,
  }) async {
    if (method == 'command.execute') return await response.future as T;
    if (method == 'session.prompt') {
      prompts.add(params);
      await response.future;
      return null as T;
    }
    return super.call<T>(method, params, requestId: requestId);
  }
}

class _IdleClient extends FakeSyncClient {
  @override
  conn.ConnectionState get state => conn.ConnectionState.idle;
  @override
  Stream<conn.ConnectionState> get connection => const Stream.empty();
  @override
  Future<void> start() async {}
  @override
  Future<void> reconnect() async {}
  @override
  Future<void> setAppState(AppState state) async {}
  @override
  Future<void> close() async {}
  @override
  Stream<JobFrame> get jobUpdates => const Stream.empty();
  @override
  Stream<SessionDelta> sessionUpdates(String sid) => const Stream.empty();
  @override
  Future<void> unsubscribe(String sid) async {}
  @override
  Future<T> call<T>(
    String method,
    Map<String, Object?> params, {
    String? requestId,
  }) async => throw const ProtocolException(ErrorCode.relayOffline, '测试不连');
}

void main() {
  Future<(AppModel, _Prefs)> boot(
    WidgetTester tester, {
    FakeClient? client,
  }) async {
    final prefs = _Prefs();
    final app = AppModel(client: client ?? _IdleClient(), prefs: prefs);
    addTearDown(app.dispose);
    await app.loadUiState();
    app.seedForTest(sid: 's1', title: 'A', updatedAt: 2, items: const []);
    app.seedForTest(sid: 's2', title: 'B', updatedAt: 1, items: const []);
    await app.openSession('s1');
    return (app, prefs);
  }

  Widget host(AppModel app) => MaterialApp(
    theme: DshTheme.dark(),
    home: ChatPage(
      app: app,
      paired: true,
      onOpenDrawer: () {},
      onNewSession: () {},
      drawer: const SizedBox.shrink(),
    ),
  );

  DshComposer composer(WidgetTester tester) =>
      tester.widget<DshComposer>(find.byType(DshComposer));
  Future<void> send(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).last, text);
    await tester.pump();
    await tester.tap(
      find.byWidgetPredicate((w) => w is DshIcon && w.name == 'paperPlane'),
    );
    await tester.pump();
    expect(composer(tester).sending, isTrue);
  }

  testWidgets('切会话立即隔离文本和键盘，慢读到的草稿不能覆盖新输入', (tester) async {
    final (app, prefs) = await boot(tester);
    prefs.slowRead = Completer<String?>();
    await tester.pumpWidget(host(app));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'A 的内容');
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await app.openSession('s2');
    await tester.pumpAndSettle();
    expect(composer(tester).controller.text, isEmpty);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.enterText(find.byType(TextField).last, 'B 新输入');
    prefs.slowRead!.complete('磁盘旧值');
    await tester.pumpAndSettle();
    expect(composer(tester).controller.text, 'B 新输入');
    await app.flushDrafts();
    expect(prefs.values['host.session_draft.s2'], contains('B 新输入'));
  });

  testWidgets('A 的发送回执只清除 A，不锁住或清空 B 的输入', (tester) async {
    final client = _DelayedSend();
    final (app, _) = await boot(tester, client: client);
    await tester.pumpWidget(host(app));
    await tester.pumpAndSettle();
    await send(tester, 'A 发出');
    final pending = app.items.whereType<MessageItem>().singleWhere(
      (item) => item.pending && item.text == 'A 发出',
    );
    await app.openSession('s2');
    await tester.pump();
    expect(app.items.any((item) => item.itemId == pending.itemId), isFalse);
    expect(composer(tester).sending, isFalse);
    await tester.enterText(find.byType(TextField).last, 'B 保留');
    client.response.complete(null);
    await tester.pumpAndSettle();
    expect(composer(tester).controller.text, 'B 保留');
    await app.flushDrafts();
    expect(await app.draftOf('s1'), isNull);
    expect(await app.draftOf('s2'), 'B 保留');
  });

  testWidgets('切到 B 后 A 发送失败，仅撤销 A 的待发消息并保留两份草稿', (tester) async {
    final client = _DelayedSend();
    final (app, _) = await boot(tester, client: client);
    await tester.pumpWidget(host(app));
    await tester.pumpAndSettle();
    await send(tester, 'A 待重试');
    expect(app.items.whereType<MessageItem>().any((m) => m.pending), isTrue);
    await app.openSession('s2');
    await tester.pump();
    await tester.enterText(find.byType(TextField).last, 'B 编辑中');
    client.response.completeError(StateError('模拟网络断开'));
    await tester.pumpAndSettle();
    expect(composer(tester).controller.text, 'B 编辑中');
    await app.openSession('s1');
    await tester.pumpAndSettle();
    expect(app.items.whereType<MessageItem>().any((m) => m.pending), isFalse);
    expect(composer(tester).controller.text, 'A 待重试');
    await app.flushDrafts();
    expect(await app.draftOf('s2'), 'B 编辑中');
  });

  testWidgets('发送在途时新写的内容不被旧回执清掉', (tester) async {
    final client = _DelayedSend();
    final (app, _) = await boot(tester, client: client);
    await tester.pumpWidget(host(app));
    await tester.pumpAndSettle();
    await send(tester, '第一句');
    await tester.enterText(find.byType(TextField).last, '第二句');
    client.response.complete(null);
    await tester.pumpAndSettle();
    expect(composer(tester).controller.text, '第二句');
    await app.flushDrafts();
    expect(await app.draftOf('s1'), '第二句');
  });

  testWidgets('待发照片仅属于选图的会话，切回仍可发送', (tester) async {
    const channel = MethodChannel('dsh/photo-picker');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'name': 'a.png',
        'mediaType': 'image/png',
        'data': 'YWJj',
        'byteCount': 3,
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final (app, _) = await boot(tester, client: FakeClient());
    await tester.pumpWidget(host(app));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('添加文件或调用指令'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('照片'));
    await tester.pumpAndSettle();
    expect(composer(tester).attachments.single.name, 'a.png');
    await app.openSession('s2');
    await tester.pumpAndSettle();
    expect(composer(tester).attachments, isEmpty);
    await app.openSession('s1');
    await tester.pumpAndSettle();
    expect(composer(tester).attachments.single.name, 'a.png');
    await tester.tap(
      find.byWidgetPredicate((w) => w is DshIcon && w.name == 'paperPlane'),
    );
    await tester.pumpAndSettle();
    expect(composer(tester).attachments, isEmpty);
  });

  testWidgets('命令未命中时只把原会话的快照作为普通消息发送', (tester) async {
    final client = _DelayedSend();
    final (app, _) = await boot(tester, client: client);
    await tester.pumpWidget(host(app));
    await tester.pumpAndSettle();
    await send(tester, '/lookup');
    await app.openSession('s2');
    await tester.pump();
    await tester.enterText(find.byType(TextField).last, 'B 的草稿');
    client.response.complete({'matched': false});
    await tester.pumpAndSettle();
    expect(client.prompts.single['sid'], 's1');
    expect(client.prompts.single['content'], [
      {'type': 'text', 'text': '/lookup'},
    ]);
    expect(composer(tester).controller.text, 'B 的草稿');
    await app.flushDrafts();
  });

  testWidgets('打字 → 防抖落盘 → 重建页面草稿还在，且不弹键盘', (tester) async {
    final (app, prefs) = await boot(tester);

    await tester.pumpWidget(host(app));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '写到一半');
    await tester.pumpAndSettle();
    // 防抖窗口过后才落盘。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(prefs.values['host.session_draft.s1'], contains('写到一半'));

    // "重启"：换一棵树，同一个 AppModel 与同一份盘。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(host(app));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField).last);
    expect(field.controller?.text, '写到一半');
    expect(
      tester.testTextInput.isVisible,
      isFalse,
      reason: '恢复草稿不许把输入法叫回来（input-focus.md 的硬规则）',
    );
  });

  testWidgets('草稿按会话：切走是空白，切回来还是原来那段', (tester) async {
    final (app, _) = await boot(tester);

    await tester.pumpWidget(host(app));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'A 的草稿');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));

    await app.openSession('s2');
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller?.text,
      isEmpty,
      reason: 'B 没草稿，不该继承 A 的字',
    );

    await app.openSession('s1');
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller?.text,
      'A 的草稿',
    );
  });
}
