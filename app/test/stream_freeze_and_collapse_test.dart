import 'dart:async';

import 'package:dsh_mobile/core/connection.dart';
import 'package:dsh_mobile/core/job.dart';
import 'package:dsh_mobile/core/recovery.dart';
import 'package:dsh_mobile/core/sync_client.dart';
import 'package:dsh_mobile/data/app_model.dart';
import 'package:dsh_mobile/model/chat_item.dart';
import 'package:dsh_mobile/model/preferences.dart';
import 'package:dsh_mobile/model/turn_groups.dart';
import 'package:dsh_mobile/theme/dsh_theme.dart';
import 'package:dsh_mobile/ui/chat_jumper.dart';
import 'package:dsh_mobile/ui/chat_page.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_test/flutter_test.dart';

import 'fake_sync_client.dart';

class _StreamTestClient extends FakeSyncClient {
  final _updates = StreamController<SessionDelta>.broadcast();

  @override
  ConnectionState get state => ConnectionState.serving;

  @override
  Stream<ConnectionState> get connection => const Stream.empty();

  @override
  Future<void> start() async {}

  @override
  Future<void> close() async {
    await _updates.close();
  }

  @override
  Stream<JobFrame> get jobUpdates => const Stream<JobFrame>.empty();

  @override
  Future<void> unsubscribe(String sid) async {}

  @override
  Stream<SessionDelta> sessionUpdates(String sid) => _updates.stream;

  void emitLive(String text) {
    _updates.add(
      SessionDelta(
        sid: 's1',
        events: const [],
        liveText: text,
        transient: const {},
      ),
    );
  }

  void emitEvents(List<SessionEvent> events) {
    _updates.add(
      SessionDelta(sid: 's1', events: events, transient: const {}),
    );
  }

  void emitSnapshot(List<SessionEvent> events) {
    _updates.add(
      SessionDelta(
        sid: 's1',
        events: events,
        transient: const {},
        outcome: RecoveryOutcome.snapshot,
      ),
    );
  }

  @override
  Future<T> call<T>(
    String method,
    Map<String, Object?> params, {
    String? requestId,
  }) async {
    if (method == 'session.list') {
      return {
        'sessions': [
          {
            'sid': 's1',
            'updatedAt': 1,
            'running': false,
            'blank': false,
            'subagent': false,
            'cwd': '/tmp',
          },
        ],
      } as T;
    }
    return <String, Object?>{} as T;
  }
}

Widget _wrapChat(AppModel app) => MaterialApp(
  theme: DshTheme.dark(),
  home: ChatPage(
    app: app,
    paired: true,
    onOpenDrawer: () {},
    onNewSession: () {},
    drawer: const SizedBox.shrink(),
  ),
);

void main() {
  test('运行中的轮次过程默认折叠成合成行，展开后恢复过程条目', () {
    const items = <ChatItem>[
      OtherItem(
        itemId: 'ts1',
        seq: 1,
        updatedAt: 1,
        turn: 1,
        eventType: 'turn/start',
      ),
      MessageItem(
        itemId: 'u1',
        seq: 2,
        updatedAt: 2,
        turn: 1,
        role: MessageRole.user,
        text: '你好',
      ),
      ReasoningItem(
        itemId: 'r1',
        seq: 3,
        updatedAt: 3,
        turn: 1,
        text: '思考中',
      ),
      ToolCallItem(
        itemId: 't1',
        seq: 4,
        updatedAt: 4,
        turn: 1,
        name: 'read',
        status: ToolCallStatus.running,
      ),
    ];

    final groups = buildTurnGroups(items);
    final collapsed = applyTurnCollapse(
      groups,
      isExpanded: (_) => false,
      collapseRunning: true,
    );
    expect(collapsed.any((e) => e is ReasoningItem), isFalse);
    expect(collapsed.any((e) => e is ToolCallItem), isFalse);
    final synthetic = collapsed.whereType<TurnProcessItem>().single;
    expect(synthetic.running, isTrue);
    expect(synthetic.messageCount, 2);

    final expanded = applyTurnCollapse(
      groups,
      isExpanded: (_) => true,
      collapseRunning: true,
    );
    expect(expanded.any((e) => e is ReasoningItem), isTrue);
    expect(expanded.any((e) => e is ToolCallItem), isTrue);
    expect(expanded.whereType<TurnProcessItem>().single.running, isTrue);
  });

  test('乐观发送消息立即上屏，并在移除失败项时清除', () async {
    final app = AppModel(client: _StreamTestClient());
    addTearDown(app.dispose);
    await app.start();
    await app.openSession('s1');

    expect(app.items, isEmpty);
    app.addOptimisticPrompt('s1', requestId: 'req-1', text: '测试不吞消息');
    expect(app.items, hasLength(1));
    final pending = app.items.single as MessageItem;
    expect(pending.text, '测试不吞消息');
    expect(pending.pending, isTrue);

    app.removeOptimisticPrompt('s1', 'req-1');
    expect(app.items, isEmpty);
  });

  testWidgets('实时流式默认折叠，点开可看实时内容；点开思考卡冻结页面并缓冲新消息', (tester) async {
    final client = _StreamTestClient();
    final app = AppModel(client: client);
    addTearDown(app.dispose);
    await app.start();
    await app.openSession('s1');

    await tester.pumpWidget(_wrapChat(app));
    await tester.pumpAndSettle();

    // 先有一条用户消息进会话流
    client.emitEvents([
      const SessionEvent(
        itemId: 'u1',
        type: 'user/message',
        seq: 1,
        time: 50,
        data: {
          'id': 'u1',
          'source': {'kind': 'user'},
          'content': [
            {'type': 'text', 'text': '你好'},
          ],
        },
      ),
    ]);
    await tester.pumpAndSettle();

    // 1. 实时流式默认折叠
    client.emitLive('实时流式输出内容');
    await tester.pumpAndSettle();
    expect(app.items, hasLength(1), reason: 'u1 应已入表');
    expect(app.liveText, '实时流式输出内容', reason: 'liveText 应已更新');
    expect(find.text('正在生成回复'), findsOneWidget);
    expect(find.text('点击查看实时过程'), findsOneWidget);
    expect(find.text('实时流式输出内容'), findsNothing);

    // 点开实时过程
    await tester.tap(find.text('正在生成回复'));
    await tester.pumpAndSettle();
    expect(find.text('实时流式输出内容'), findsOneWidget);

    // 2. 落盘一条带思考过程的助手回答
    client.emitEvents([
      const SessionEvent(
        itemId: 'a1',
        type: 'assistant/message',
        seq: 2,
        time: 100,
        data: {
          'message': {
            'id': 'a1',
            'content': [
              {'type': 'reasoning', 'text': '第一行摘要\n第二行详细思考内容'},
              {'type': 'text', 'text': '最终回答'},
            ],
          },
        },
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('思考过程'), findsOneWidget);
    expect(find.text('第二行详细思考内容'), findsNothing, reason: '思考正文默认收起');

    // 点开思考卡 → 页面冻结
    await tester.tap(find.text('思考过程'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第二行详细思考内容'), findsOneWidget);

    // 后台来了新消息 → 冻结期间先缓冲并提示，不立刻顶进列表
    client.emitEvents([
      const SessionEvent(
        itemId: 'u2',
        type: 'user/message',
        seq: 3,
        time: 200,
        data: {
          'id': 'u2',
          'source': {'kind': 'user'},
          'content': [
            {'type': 'text', 'text': '冻结后新发的消息'},
          ],
        },
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('有新内容 · 点击同步并回到底部'), findsOneWidget);
    expect(find.text('冻结后新发的消息'), findsNothing);

    // 点击同步解除冻结 → 新消息出现
    await tester.tap(find.text('有新内容 · 点击同步并回到底部'));
    await tester.pumpAndSettle();
    expect(find.text('冻结后新发的消息'), findsOneWidget);
    expect(find.text('有新内容 · 点击同步并回到底部'), findsNothing);
  });

  testWidgets('展开多张思考卡时，关闭其中一张仍保持阅读冻结，直到全部收起', (tester) async {
    final client = _StreamTestClient();
    final app = AppModel(client: client);
    addTearDown(app.dispose);
    await app.start();
    await app.openSession('s1');

    await tester.pumpWidget(_wrapChat(app));
    await tester.pumpAndSettle();

    client.emitEvents([
      const SessionEvent(
        itemId: 'a1',
        type: 'assistant/message',
        seq: 1,
        time: 100,
        data: {
          'message': {
            'id': 'a1',
            'content': [
              {'type': 'reasoning', 'text': '思考一\n细节一'},
              {'type': 'text', 'text': '回答一'},
            ],
          },
        },
      ),
      const SessionEvent(
        itemId: 'a2',
        type: 'assistant/message',
        seq: 2,
        time: 200,
        data: {
          'message': {
            'id': 'a2',
            'content': [
              {'type': 'reasoning', 'text': '思考二\n细节二'},
              {'type': 'text', 'text': '回答二'},
            ],
          },
        },
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('思考过程'), findsNWidgets(2));

    // reverse: true 列表下 at(0) 为最新一条 (a2 / 细节二)，at(1) 为较早一条 (a1 / 细节一)
    await tester.tap(find.text('思考过程').at(0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('思考过程').at(1));
    await tester.pumpAndSettle();
    expect(find.textContaining('细节一'), findsOneWidget);
    expect(find.textContaining('细节二'), findsOneWidget);

    // 关闭其中一张（a2 / at(0)）：另一张卡（a1 / 细节一）仍展开，因此冻结依然保持
    await tester.tap(find.text('思考过程').at(0));
    await tester.pumpAndSettle();
    expect(find.textContaining('细节二'), findsNothing);
    expect(find.textContaining('细节一'), findsOneWidget);

    client.emitEvents([
      const SessionEvent(
        itemId: 'u-frozen',
        type: 'user/message',
        seq: 3,
        time: 300,
        data: {
          'id': 'u-frozen',
          'source': {'kind': 'user'},
          'content': [
            {'type': 'text', 'text': '另一张卡仍展开时缓冲的消息'},
          ],
        },
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('有新内容 · 点击同步并回到底部'), findsOneWidget);
    expect(find.text('另一张卡仍展开时缓冲的消息'), findsNothing);

    // 关闭最后一张展开的思考卡（a1 / at(1)） → 自动同步并解除冻结
    await tester.tap(find.text('思考过程').at(1));
    await tester.pumpAndSettle();
    expect(find.text('另一张卡仍展开时缓冲的消息'), findsOneWidget);
    expect(find.text('有新内容 · 点击同步并回到底部'), findsNothing);
  });

  testWidgets('全部展开模式（fullyOpen）下运行中轮次不会误冻结页面', (tester) async {
    final client = _StreamTestClient();
    final app = AppModel(client: client);
    addTearDown(app.dispose);
    await app.start();
    await app.setTranscriptView(TranscriptView.fullyOpen);
    await app.openSession('s1');

    await tester.pumpWidget(_wrapChat(app));
    await tester.pumpAndSettle();

    client.emitEvents([
      const SessionEvent(
        itemId: 'ts-open',
        type: 'turn/start',
        seq: 1,
        time: 100,
        data: {'turn': 1},
      ),
      const SessionEvent(
        itemId: 'u-open',
        type: 'user/message',
        seq: 2,
        time: 110,
        data: {
          'id': 'u-open',
          'source': {'kind': 'user'},
          'content': [
            {'type': 'text', 'text': '全展测试消息'},
          ],
        },
      ),
    ]);
    await tester.pumpAndSettle();

    // 紧接发来另一条事件，不应被冻结为缓冲提示
    client.emitEvents([
      const SessionEvent(
        itemId: 'a-open',
        type: 'assistant/message',
        seq: 3,
        time: 120,
        data: {
          'message': {
            'id': 'a-open',
            'content': [
              {'type': 'text', 'text': '全展模式直出回答'},
            ],
          },
        },
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('有新内容 · 点击同步并回到底部'), findsNothing);
    expect(find.textContaining('全展模式直出回答'), findsOneWidget);
  });

  testWidgets('冻结期间仍可点开/收起其他轮次的过程行，且不误报有新内容', (tester) async {
    final client = _StreamTestClient();
    final app = AppModel(client: client);
    addTearDown(app.dispose);
    await app.start();
    await app.openSession('s1');

    await tester.pumpWidget(_wrapChat(app));
    await tester.pumpAndSettle();

    client.emitEvents([
      const SessionEvent(
        itemId: 'ts1',
        type: 'turn/start',
        seq: 1,
        time: 100,
        data: {'turn': 1},
      ),
      const SessionEvent(
        itemId: 'r1',
        type: 'assistant/message',
        seq: 2,
        time: 120,
        data: {
          'message': {
            'id': 'r1',
            'content': [
              {'type': 'reasoning', 'text': '第一轮思考正文'},
            ],
          },
        },
      ),
      const SessionEvent(
        itemId: 'te1',
        type: 'turn/end',
        seq: 3,
        time: 150,
        data: {
          'turn': 1,
          'reason': {'kind': 'completed'},
        },
      ),
      const SessionEvent(
        itemId: 'ts2',
        type: 'turn/start',
        seq: 4,
        time: 180,
        data: {'turn': 2},
      ),
      const SessionEvent(
        itemId: 'a2',
        type: 'assistant/message',
        seq: 5,
        time: 200,
        data: {
          'message': {
            'id': 'a2',
            'content': [
              {'type': 'reasoning', 'text': '摘要行\n冻结源思考详情'},
              {'type': 'text', 'text': '第二轮正文'},
            ],
          },
        },
      ),
    ]);
    await tester.pumpAndSettle();

    // 第一轮已收口且不是最新轮，默认折叠
    expect(find.text('第一轮思考正文'), findsNothing);

    // 点开第二轮的思考卡触发阅读冻结
    await tester.tap(find.text('思考过程'));
    await tester.pumpAndSettle();
    expect(find.textContaining('冻结源思考详情'), findsOneWidget);

    // 在冻结状态下点击第一轮的过程摘要行展开第一轮过程
    await tester.tap(find.text('第 1 轮'));
    await tester.pumpAndSettle();

    expect(find.text('有新内容 · 点击同步并回到底部'), findsNothing);
    expect(find.text('第一轮思考正文'), findsOneWidget);
  });

  testWidgets('冻结期间底层快照变少时，保持冻结条目数、滚动跳转钮与冻结行 key 状态', (
    tester,
  ) async {
    final client = _StreamTestClient();
    final app = AppModel(client: client);
    addTearDown(app.dispose);
    await app.start();
    await app.openSession('s1');

    await tester.pumpWidget(_wrapChat(app));
    await tester.pumpAndSettle();

    client.emitEvents([
      const SessionEvent(
        itemId: 'u1',
        type: 'user/message',
        seq: 1,
        time: 50,
        data: {
          'id': 'u1',
          'source': {'kind': 'user'},
          'content': [
            {'type': 'text', 'text': '历史提问一'},
          ],
        },
      ),
      const SessionEvent(
        itemId: 'a1',
        type: 'assistant/message',
        seq: 2,
        time: 100,
        data: {
          'message': {
            'id': 'a1',
            'content': [
              {'type': 'reasoning', 'text': '摘要行\n冻结详情正文'},
              {'type': 'text', 'text': '第一轮回答'},
            ],
          },
        },
      ),
      const SessionEvent(
        itemId: 'u2',
        type: 'user/message',
        seq: 3,
        time: 150,
        data: {
          'id': 'u2',
          'source': {'kind': 'user'},
          'content': [
            {'type': 'text', 'text': '历史追问二'},
          ],
        },
      ),
    ]);
    await tester.pumpAndSettle();

    expect(tester.widget<ChatJumper>(find.byType(ChatJumper)).itemCount, 3);
    await tester.tap(find.text('思考过程'));
    await tester.pumpAndSettle();
    expect(find.textContaining('冻结详情正文'), findsOneWidget);

    // 冻结期间下发较短的新快照（3 条 → 1 条）：
    // 1. ChatJumper 应仍按冻结快照的 3 条计数，而不是底层最新的 1 条；
    // 2. 不应按新快照裁剪 `_keysById`，否则冻结中的 `a1` 会重建并收起思考卡。
    client.emitSnapshot([
      const SessionEvent(
        itemId: 'u-reset',
        type: 'user/message',
        seq: 4,
        time: 200,
        data: {
          'id': 'u-reset',
          'source': {'kind': 'user'},
          'content': [
            {'type': 'text', 'text': '快照重置后的唯一消息'},
          ],
        },
      ),
    ]);
    await tester.pumpAndSettle();

    expect(tester.widget<ChatJumper>(find.byType(ChatJumper)).itemCount, 3);
    expect(find.textContaining('冻结详情正文'), findsOneWidget);
    expect(find.text('快照重置后的唯一消息'), findsNothing);
    expect(find.text('有新内容 · 点击同步并回到底部'), findsOneWidget);

    await tester.tap(find.text('有新内容 · 点击同步并回到底部'));
    await tester.pumpAndSettle();
    expect(tester.widget<ChatJumper>(find.byType(ChatJumper)).itemCount, 1);
    expect(find.text('快照重置后的唯一消息'), findsOneWidget);
  });
}
