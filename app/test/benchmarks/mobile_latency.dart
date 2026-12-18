/// 用 flutter test --no-pub -r expanded test/benchmarks/mobile_latency.dart 对比同机耗时。
/// 每次测量都新建页面和缓存。只断言结果，避免把机器负载当成回归。
library;

import 'package:dsh_mobile/core/endpoint.dart';
import 'package:dsh_mobile/core/endpoint_transport.dart';
import 'package:dsh_mobile/core/transport.dart';
import 'package:dsh_mobile/data/app_model.dart';
import 'package:dsh_mobile/data/item_derivations.dart';
import 'package:dsh_mobile/model/chat_item.dart';
import 'package:dsh_mobile/theme/dsh_theme.dart';
import 'package:dsh_mobile/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../widget_test.dart' show FakeClient;

const _turns = 1000;

List<ChatItem> _history() => [
  for (var i = 1; i <= _turns; i++) ...[
    OtherItem(
      itemId: 's:$i',
      seq: 4 * i,
      updatedAt: 1,
      turn: i,
      eventType: 'turn/start',
    ),
    ToolCallItem(
      itemId: 't:$i',
      seq: 4 * i + 1,
      updatedAt: 1,
      turn: i,
      name: 'Edit',
      status: ToolCallStatus.completed,
      changedPath: 'src/a$i.ts',
    ),
    MessageItem(
      itemId: 'm:$i',
      seq: 4 * i + 2,
      updatedAt: 1,
      turn: i,
      role: MessageRole.assistant,
      text: '已修改 `a$i.ts`。\n\n${'文件改动说明。' * 120}',
    ),
    TurnProcessItem(itemId: 'p:$i', seq: 4 * i + 3, updatedAt: 1, turn: i),
  ],
];

void _report(String label, List<int> samples) {
  samples.sort();
  debugPrint(
    '$label median ${samples[samples.length ~/ 2]} us (n=${samples.length})',
  );
}

class _Dial implements ChannelTransport {
  _Dial(this.endpoint);
  final Endpoint endpoint;

  @override
  Future<Stream<TransportEvent>> connect() async {
    if (endpoint.kind == EndpointKind.direct) {
      throw const TransportException('connection refused');
    }
    return const Stream.empty();
  }

  @override
  Future<void> close() async {}
  @override
  bool send(String line) => true;
}

void main() {
  test('三条直连立即失败，第四条中转成功', () async {
    final endpoints = [
      for (var i = 1; i <= 3; i++)
        Endpoint(kind: EndpointKind.direct, url: 'ws://192.168.0.$i'),
      const Endpoint(kind: EndpointKind.relay, url: 'wss://relay.example'),
    ];
    final times = <int>[];
    for (var i = 0; i < 5; i++) {
      final dial = EndpointTransport(
        endpointsOf: () => endpoints,
        factory: _Dial.new,
      );
      final watch = Stopwatch()..start();
      await dial.connect();
      times.add(watch.elapsedMicroseconds);
      expect(dial.activeEndpoint, endpoints.last);
      await dial.close();
    }
    _report('fallback', times);
  });

  testWidgets('长对话首帧与可见消息的文件提及', (tester) async {
    final rows = _history();
    final messages = rows.reversed.whereType<MessageItem>().take(12).toList();
    final mentions = <int>[];
    final frames = <int>[];
    for (var i = 0; i < 11; i++) {
      final derived = ItemDerivations(() => rows);
      final watch = Stopwatch()..start();
      final matches = messages.map(derived.fileMentionsOf).nonNulls.length;
      if (i >= 2) mentions.add(watch.elapsedMicroseconds);
      expect(matches, 12);
      final app = AppModel(client: FakeClient());
      app.seedForTest(sid: 'long', title: 'long', updatedAt: 1, items: rows);
      await app.openSession('long');
      expect(app.items, hasLength(rows.length));
      final widget = MaterialApp(
        theme: DshTheme.dark(),
        home: ChatPage(
          app: app,
          paired: true,
          onOpenDrawer: () {},
          onNewSession: () {},
          drawer: const Drawer(),
        ),
      );
      watch.reset();
      await tester.pumpWidget(widget);
      if (i >= 2) frames.add(watch.elapsedMicroseconds);
      expect(find.byTooltip('打开 src/a$_turns.ts'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    }
    _report('mentions', mentions);
    _report('first pump', frames);
  });
}
