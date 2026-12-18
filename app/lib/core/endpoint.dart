/// 中转地址的统一边界：默认 WSS；明文 `ws://` 分两档放行。
library;

import 'errors.dart';

/// 校验中转/直连地址：默认 WSS，明文 `ws://` 分两档放行。
///
/// - **非公网**（回环 / 私网 / CGNAT / link-local / ULA）：[allowInsecureLocal]。
///   局域网直连、组网（Tailscale 的 100.64/10）都走这一档。
/// - **公网**：[allowInsecurePublic]，**只给用户显式确认过的自部署中转**。
///
/// 两档的安全前提同一条：握手提供双向身份认证（公钥在配对时钉死，契约 §12.1），
/// 握手后的业务内容由 AEAD 保护（`core/box.dart`）。明文会暴露帧大小与时序，
/// 也不保护握手前的 HTTP 换票请求（含已配对设备的 Bearer 令牌）。
///
/// 判据从"仅回环"扩到"回环 + 私网 + CGNAT + link-local + ULA"的取舍见
/// `.agents/notes/implemented/2026-10-14-endpoint-switching-lan-direct.md`；
/// 公网明文这一档的取舍见
/// `.agents/notes/implemented/2026-10-29-plaintext-public-relay-for-self-hosting.md`。
Uri checkedRelayUri(
  String value, {
  bool allowInsecureLocal = false,
  bool allowInsecurePublic = false,
  bool allowQuery = false,
}) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      (!allowQuery && uri.hasQuery)) {
    throw const ProtocolException(ErrorCode.badFrame, '中转地址不合法，不能包含凭据或额外参数');
  }
  final plaintext = uri.scheme == 'ws';
  final allowedPlaintext =
      plaintext &&
      ((allowInsecureLocal && isPrivateOrLoopback(uri.host)) ||
          allowInsecurePublic);
  if (uri.scheme != 'wss' && !allowedPlaintext) {
    throw const ProtocolException(
      ErrorCode.badFrame,
      '必须使用 WSS；明文仅限非公网地址，或用户已确认的自部署中转',
    );
  }
  return uri;
}

/// 设备升级 URL：`<根>/ws/device?ticket=<票>`（契约 §2 的连接建立）。
///
/// 票**进 URL** 是刻意的：它是为进 URL 而生的一次性凭据（60 秒有效、用过即废），
/// 所以"URL 会进日志"这条风险被压到最小；而设备令牌与主种子**绝不进 URL**。
///
/// `relayUrl` 来自二维码，形如 `ws://host:port`（**不带路径**）。万一带了路径
/// （配置里写过 `/ws/connector`，那是电脑侧拨号用的那条），这里只取 scheme + authority
/// —— 与 [httpBaseOf] 同一条纪律。两处都"丢掉路径"，否则会拼出
/// `/ws/connector/ws/device`（404，而中转对 404 只 `log?.debug`，手机侧看起来像"连不上"）。
String deviceUpgradeUrl(String relayUrl, String ticket) {
  final uri = Uri.parse(relayUrl);
  return '${uri.scheme}://${uri.authority}/ws/device'
      '?ticket=${Uri.encodeQueryComponent(ticket)}';
}

/// 中转端点的**规范形状**：只留 `scheme://authority`（路径与参数都不属于地址）。
///
/// 为什么必须规范化：中转的路径是**协议定的**（`/ws-ticket`、`/ws/device`），
/// 地址里带不带路径在语义上无关 —— 但 `url` 是端点身份的一半（[endpointIdOf]），
/// 两种写法就成了**两条端点**：同一台中转在表里出现两条，竞速时互相顶掉
/// （中转对同一设备只留一条数据通道，`relay/src/server.ts` 的 `replaced`）。
///
/// 带路径的那种写法从哪来：电脑侧的 `relayUrl` 常写成
/// `wss://host/ws/connector` —— 那是**连接器**拨号的路径，而且它自己会拼
/// （`connector/src/transport/relay-link.ts` 的 `base.pathname = '/ws/connector'`）；
/// 二维码把配置里的值原样带出来（`connector/src/pairing.ts:219`），
/// 于是手机收到的就是带路径的那一条。
///
/// **直连不动**：它可能真的挂在反代的某个路径后面，剥掉就拨错门了。
///
/// Note: 为什么在入口处就规范、而不是用到时再剥 —— 见
/// `.agents/notes/implemented/2026-11-01-relay-url-is-a-root.md`
Endpoint canonicalEndpoint(Endpoint endpoint) {
  if (endpoint.kind != EndpointKind.relay) return endpoint;
  final uri = Uri.tryParse(endpoint.url);
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return endpoint;
  final url = '${uri.scheme}://${uri.authority}';
  if (url == endpoint.url) return endpoint;
  return Endpoint(
    kind: endpoint.kind,
    url: url,
    label: endpoint.label,
    manual: endpoint.manual,
    hostId: endpoint.hostId,
  );
}

/// 内置中转的根地址（开箱即用的那一个）。
///
/// **是可替换的构建参数**：`--dart-define=BUILTIN_RELAY=wss://your.relay`。
/// 默认值就是这个项目自己的中转（域名来历、TLS 与续期见
/// `.agents/notes/implemented/2026-10-31-relay-tls-zerossl.md`）。
///
/// 地址不是秘密：每一张配对载荷里都带着它（`protocol/` 的 `relay` 字段）。
/// 它只在这里出现一次，是因为"添加端点"里那一栏要**预选它、并且能一键切回它**
/// （用户换了自己的中转之后，还想用回内置的那个）。
const String kBuiltinRelayUrl = String.fromEnvironment(
  'BUILTIN_RELAY',
  defaultValue: 'wss://dsh.0t0.me',
);

/// 端点种类：决定**怎么拨**，不决定"能不能拨"。
///
/// 两者拨通之后的每一帧都走同一条路（握手、封箱、方法面）——
/// 区别只在"要不要先换一张票"。
enum EndpointKind {
  /// 经中转：每次建连换一张一次性票，拨 `/ws/device?ticket=<票>`。
  relay,

  /// 局域网直连：裸 WS，无票、无路径。
  ///
  /// 鉴权就是 §4.1 的握手本身（未配对设备在 `hello` 处被
  /// `protocol/not-paired` 拒），所以直连面**没有第二层令牌**。
  direct,
}

/// 端点的稳定 id：**归属 + 地址**。
///
/// `hostId` 是那台电脑的 Ed25519 公钥（空 = 不知道归属，退回旧形状：id 就是 url）。
/// 两台电脑先后用同一个局域网地址时，它们是**两条不同的记录**：
///
/// - `hidden` / `succeeded` / `attempts` / "记住的那条" 全按这个 id 记账，
///   所以 B 不会继承 A 的"成功过"与"记住"（`proposed/2026-10-29-one-phone-many-computers.md`
///   决策 9）；
/// - 分隔符只是拼接，**没有谁去拆它**（id 是不透明身份，不是可解析的复合键）。
///
/// 迁移：旧落盘里的 id 是裸 url，`platform/pairing_store.dart` 在读取时
/// 按当时那份凭据的电脑公钥补上前缀（一次性、幂等）。
//
// Note: 为什么身份要带归属 —— 见
// `.agents/notes/implemented/2026-10-30-endpoint-and-ui-state-host-scoping.md`。
String endpointIdOf(String url, {String hostId = ''}) =>
    hostId.isEmpty ? url : '$hostId|$url';

/// 一个可拨的连接端点。
///
/// **值是身份，不是秘密**：它可以安全地落盘、进日志、显示在设置页上。
/// 与端点相关的秘密只有设备令牌与主种子，而它们在 [PairedCredentials] 里，
/// 不在这里（`platform/pairing_store.dart`）。
class Endpoint {
  const Endpoint({
    required this.kind,
    required this.url,
    this.label = '',
    this.manual = false,
    this.hostId = '',
  });

  final EndpointKind kind;

  /// 拨号地址。`relay` 是中转根地址（`ws://host:port`，不带路径）；
  /// `direct` 是电脑侧直连监听面的完整地址。
  final String url;

  /// 给人看的名字（"同一 WiFi" / "中转" / 网卡名）。空表示让界面自己造一个。
  final String label;

  /// 用户手填的条目（不是连接器自报的）。
  ///
  /// **它永不被自动剪枝**：用户自己输进来的地址是他的意图，而"连接器这次没报"
  /// 只说明电脑此刻不在那个网络 —— 家里与公司两个地址必须能同时留着。
  ///
  /// 剪枝规则见 `data/endpoint_book.dart` 的 `mergeDiscoveredEndpoints`
  /// （`data/app_model.dart` 上那个同名方法是转发，不是第二份实现）。
  final bool manual;

  /// 这条地址是哪台电脑报的（那台电脑的 Ed25519 公钥 `pcSignPubHex`；空 = 不知道）。
  ///
  /// **不用配对载荷里的 `pcId`**：它是连接器 id，默认就是 `"local"`，两台电脑会撞。
  /// 公钥是配对时钉死的（契约 §12.1），天生唯一。
  ///
  /// **它让"同一台电脑换了地址"与"换了一台电脑"区别得开**：前者要保留
  /// （只是暂时拨不通），后者永远拨不通（对端身份不同，握手必被
  /// `protocol/not-paired` 拒）—— 留着它只会让每一轮拨号多等一个超时。
  ///
  /// 与 [manual] 同一条先例：**只在手机自己的落盘里出现**，连接器的
  /// `endpoint.describe` 不报它（它不知道也不该知道"这台手机曾经连过谁"）。
  final String hostId;

  /// 稳定标识：`hostId|url`（没有归属时就是 url，见 [endpointIdOf]）。
  ///
  /// 不另设 id 字段：那会出现"两个字段谁是身份"的问题。
  /// [operator ==] 与 [hashCode] **同样按 id**（kind 与 label 是属性，
  /// 不是身份）—— 否则"`contains(endpoint)`"与"按 id 找"会给出不同答案，
  /// 而合并规则用的是后者。
  ///
  /// **带上 hostId 是多机的前提**：只按 url 记身份时，两台电脑先后用同一个
  /// 局域网地址会共用一条记录、一份"成功过"与一个"记住的那条"。
  String get id => endpointIdOf(url, hostId: hostId);

  /// 换来源标记（合并时保留已存条目的 manual 标记用）。
  Endpoint withManual(bool manual) => Endpoint(
    kind: kind,
    url: url,
    label: label,
    manual: manual,
    hostId: hostId,
  );

  /// 盖上"这条地址来自哪台电脑"（合并时由 `EndpointBook` 用当前凭据的电脑公钥盖）。
  Endpoint withHost(String hostId) => Endpoint(
    kind: kind,
    url: url,
    label: label,
    manual: manual,
    hostId: hostId,
  );

  @override
  bool operator ==(Object other) => other is Endpoint && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() =>
      'Endpoint(${kind.name}, $url'
      '${label.isEmpty ? '' : ', $label'}'
      '${manual ? ', manual' : ''})';
}

/// 端点 → JSON。**两端共用一个形状**：连接器的 `endpoint.describe` 应答
/// 与手机的落盘用同一套键，少一处会漂移的地方。
///
/// `label` 可缺：它不是身份，缺了让界面自己造一个。
/// `manual` 只在**手机自己的落盘**里出现 —— 连接器不知道也不该知道这件事
/// （它是"这台手机信不信这个地址"，不是"电脑有没有这个地址"）。
Map<String, Object?> endpointToJson(Endpoint endpoint) => {
  'kind': endpoint.kind.name,
  'url': endpoint.url,
  if (endpoint.label.isNotEmpty) 'label': endpoint.label,
  if (endpoint.manual) 'manual': true,
  if (endpoint.hostId.isNotEmpty) 'hostId': endpoint.hostId,
};

/// JSON → 端点。认不出返回 `null`（**不猜**：缺 `kind` 或 `url` 的条目
/// 拨不出去，而一个拨不出去的端点会让整条链在很后面才失败）。
Endpoint? endpointFromJson(Object? raw) {
  if (raw is! Map) return null;
  final kind = raw['kind'];
  final url = raw['url'];
  if (kind is! String || url is! String || url.isEmpty) return null;
  final resolved = switch (kind) {
    'relay' => EndpointKind.relay,
    'direct' => EndpointKind.direct,
    _ => null,
  };
  if (resolved == null) return null;
  final label = raw['label'];
  final hostId = raw['hostId'];
  return Endpoint(
    kind: resolved,
    url: url,
    label: label is String ? label : '',
    manual: raw['manual'] == true,
    hostId: hostId is String ? hostId : '',
  );
}

/// 解 `endpoint.describe` 的应答：`{ endpoints: [{kind, url, label?}, …] }`。
///
/// 认不出返回空表（**不猜**）：一个拨不出去的端点会让整条链在很后面才失败。
/// 连接器侧的同名实现见 `connector/src/endpoints.ts` 的 `describeEndpoints`。
List<Endpoint> parseEndpointList(Object? raw) {
  if (raw is! Map) return const [];
  final list = raw['endpoints'];
  if (list is! List) return const [];
  final out = <Endpoint>[];
  for (final entry in list) {
    final endpoint = endpointFromJson(entry);
    if (endpoint != null) out.add(endpoint);
  }
  return out;
}

/// 合并端点表：**已知的原位更新（顺序不动），未知的追加到末尾。**
///
/// 为什么不是"用发现结果整份覆盖"：
/// - 覆盖会抹掉用户手动排的偏好序（把直连放第一位是有意为之）；
/// - 连接器某次少报一个（例如直连刚好在重启）就把手机里的条目删了，
///   而重新学到它要再等一次连接。
///
/// **为什么未知的追加到末尾，而不是按 kind 插队**：曾经 `direct` 被插到第一个
/// `relay` 之前，于是"用户把中转设为首选"会在连接器报出一个**新**直连时被
/// 悄悄挤到第二位 —— 用户的选择被自动发现冲掉了。而"同一 WiFi 优先直连"
/// 这个意图现在由 [dialOrder] 在**拨号时**按真实网段判断，不需要靠插入位置表达。
///
/// 已知条目原位更新时**保留已存的 [Endpoint.manual] 标记**：用户手填的地址
/// 被连接器也报了一次之后不能变成"自报的"，否则它会被剪枝规则误删。
List<Endpoint> mergeEndpoints(
  List<Endpoint> stored,
  List<Endpoint> discovered,
) {
  final merged = List<Endpoint>.of(stored);
  for (final fresh in discovered) {
    final index = merged.indexWhere((e) => e.id == fresh.id);
    if (index >= 0) {
      final kept = merged[index];
      merged[index] = Endpoint(
        kind: fresh.kind,
        url: fresh.url,
        label: fresh.label.isEmpty ? kept.label : fresh.label,
        manual: kept.manual,
        // 连接器**不报** hostId（它不知道这台手机连过谁）；报里空着就沿用已存的，
        // 否则一处漏盖会让"换了一台电脑"判不出来。
        hostId: fresh.hostId.isEmpty ? kept.hostId : fresh.hostId,
      );
    } else {
      merged.add(fresh);
    }
  }
  return merged;
}

/// 两个 IPv4 地址**前向匹配的八位组个数**（不是 IPv4 就是 0）。
///
/// 判"是不是同一网段"用 **>= 3（同一 /24）**，不用"同 /16"：
/// 这台机器同时有 `192.168.1.4`（WiFi）与 `192.168.2.41`（以太网），
/// 按 /16 会把它们判成同一网段，于是"在 WiFi 上却先去拨以太网那条" ——
/// 正好是这套排序要避免的事。家用 / 公司分配基本都是 /24，代价可接受：
/// 判错的只是**顺序**，那条仍然会被试到。
int subnetScore(String myIpv4, String endpointUrl) {
  final mine = _ipv4(myIpv4);
  final theirs = _ipv4OfUrl(endpointUrl);
  if (mine == null || theirs == null) return 0;
  var score = 0;
  for (var i = 0; i < 4; i += 1) {
    if (mine[i] != theirs[i]) break;
    score += 1;
  }
  return score;
}

/// 同一 /24 就算"同网段"（理由见 [subnetScore]）。
bool sameSubnet(String myIpv4, String endpointUrl) =>
    subnetScore(myIpv4, endpointUrl) >= 3;

/// 端点失败后的**冷却窗口**：这段时间内把它排到队尾（不删、不永久降权）。
///
/// 取值依据（不是拍脑袋）：直连超时 3s、中转 10s（`platform/transport_factory.dart`），
/// 而连接层的退避重连上限是 10s（`app-channel-client.md` §2.2 的恢复语义）。
/// 60s ≈ 好几轮退避重试 —— 刚好够"这台机器这次真的不在那儿"沉淀下来，
/// 又短到"网络回来了"能在一分钟内被重新用上。**成功即清**，不留任何长期惩罚。
const Duration kEndpointCooldown = Duration(seconds: 60);

/// 这条端点此刻是不是**刚失败过、还在冷却里**。
///
/// 没有时间戳（旧记录 / 装配层没给）时一律当"没冷却"：**不猜**。
/// 时钟回拨（`nowMs < atMs`）也当没冷却 —— 宁可多试一次，不要因为时间跳变把一个
/// 好端点的机会永久拿掉。
bool isCooling(
  EndpointAttempt? attempt, {
  required int nowMs,
  Duration cooldown = kEndpointCooldown,
}) {
  if (attempt == null || attempt.ok) return false;
  final at = attempt.atMs;
  if (at == null) return false;
  final age = nowMs - at;
  if (age < 0) return false;
  return age < cooldown.inMilliseconds;
}

/// 拨号顺序：**记住的那条 → 同网段的 → 其余（本机）→ 别的电脑报的 → 冷却中的。**
///
/// ## 为什么是这个顺序
///
/// - **记住的那条先试**：同一台电脑很少换地址（DHCP 租约 / 固定分配），
///   上次通了这次大概率还通，先试它是最省的。
/// - **同网段的次之**：只有"记住的那条拨不通"才需要这一步 —— 换了地点
///   （家 ⇄ 公司）时，用户列表里另一条地址正躺在**当前**这个网段里。
///   这一步要的是 `myIpv4`，而它是**当前**的真实地址，所以换网后自动对。
/// - **其余按用户排的顺序**：用户的手动排序在"都不是同网段"时就是唯一依据。
/// - **别的电脑报的排在后面**：它们永远拨不通（对端身份不同），但**不删**
///   —— 换回那台电脑时还要用；只是不该跟当前电脑的地址抢时间。
/// - **冷却中的排最后**：刚失败过的地址这一轮不该再占一次超时；条目仍在，
///   窗口一过自动回到它原来的桶（`kEndpointCooldown`）。
///
/// 它**不删任何条目**：排序只是尝试顺序，全试完仍然全失败才是真失败。
/// 也不做"永久降权"：那是"出门一次就再也回不到直连"的来源。
///
/// [myIpv4] 拿不到（移动网络、权限受限）时退化成"记住的 + 用户顺序" —— 不猜。
/// [currentHostId] 空（未装配 / 旧凭据）时不按电脑分桶。
/// [nowMs] 不给就不判冷却（排序与旧版完全一致）。
List<Endpoint> dialOrder(
  List<Endpoint> endpoints, {
  String? myIpv4,
  String? rememberedEndpointId,
  String? currentHostId,
  Map<String, EndpointAttempt> attempts = const {},
  int? nowMs,
}) {
  if (endpoints.length <= 1) return List<Endpoint>.of(endpoints);

  bool isThisHost(Endpoint endpoint) =>
      currentHostId == null ||
      currentHostId.isEmpty ||
      endpoint.hostId.isEmpty ||
      endpoint.hostId == currentHostId;

  bool cooled(Endpoint endpoint) =>
      nowMs != null && isCooling(attempts[endpoint.id], nowMs: nowMs);

  Endpoint? remembered;
  if (rememberedEndpointId != null) {
    for (final endpoint in endpoints) {
      // **按 id 找，不按 url**：同一地址属于两台电脑时，"记住的那条"只该是
      // 当前这台的那一条（`endpointIdOf`）。
      if (endpoint.id == rememberedEndpointId) {
        remembered = endpoint;
        break;
      }
    }
    // 记住的那条刚刚失败：它也要排队尾，不再首试（否则每轮都为它白等一个超时）。
    if (remembered != null && cooled(remembered)) remembered = null;
  }

  final inSubnet = <Endpoint>[];
  final rest = <Endpoint>[];
  final otherHost = <Endpoint>[];
  final cooling = <Endpoint>[];
  for (final endpoint in endpoints) {
    if (remembered != null && endpoint.id == remembered.id) continue;
    if (cooled(endpoint)) {
      cooling.add(endpoint);
    } else if (!isThisHost(endpoint)) {
      otherHost.add(endpoint);
    } else if (myIpv4 != null && sameSubnet(myIpv4, endpoint.url)) {
      inSubnet.add(endpoint);
    } else {
      rest.add(endpoint);
    }
  }
  return <Endpoint>[
    ?remembered,
    ...inSubnet,
    ...rest,
    ...otherHost,
    ...cooling,
  ];
}

/// 端点表的**附属状态**：拨号顺序要用的那几样路由记忆。
///
/// 它们与端点表分开存：每次拨通都会改"记住的那条"，而整张表不需要重写。
/// 三者都**不含秘密**（就是地址与集合），所以落盘不需要加密存储。
class EndpointMeta {
  const EndpointMeta({
    this.rememberedEndpointId,
    this.hiddenEndpointIds = const {},
    this.succeededEndpointIds = const {},
  });

  /// 上次拨通的那个端点（`dialOrder` 的第一优先）—— **存 id 不存 url**。
  ///
  /// 存 url 会在多机下串台：两台电脑共用同一个局域网地址时，切到 B 之后
  /// "记住的那条"仍指向 A 的那一条（`endpointIdOf` 的解释）。
  final String? rememberedEndpointId;

  /// 用户藏掉的端点 id（连接器再报也不加回来）。
  final Set<String> hiddenEndpointIds;

  /// 曾经成功过的端点 id（剪枝的豁免依据）。
  final Set<String> succeededEndpointIds;
}

/// 点名连接的结论（成功，或失败原因）。
///
/// 与 [EndpointAttempt] 分开：那个是"每轮拨号的账"（跨连接保留，供界面显示通不通）；
/// 这个是"用户刚点的那一次"的结论 —— 一次点名只产生一个，用户关掉就没了。
class EndpointRequestResult {
  const EndpointRequestResult({
    required this.endpoint,
    required this.ok,
    this.reason,
  });

  final Endpoint endpoint;
  final bool ok;

  /// 失败原因（`ok = true` 时为 `null`）。
  final String? reason;
}

/// 解出 IPv4 四段；不是 IPv4 文本时返回 `null`。
List<int>? _ipv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return null;
  final out = <int>[];
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return null;
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return null;
    out.add(value);
  }
  return out;
}

/// 从端点 url 里取 IPv4（IPv6 与域名一律返回 `null` —— 不猜）。
List<int>? _ipv4OfUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  var host = uri.host;
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  return _ipv4(host);
}

/// 一次**拨号**的结果（`EndpointTransport` 每试一个端点报一次）。
///
/// 它是**事实的记录，不是状态的推断**：`ok = false` 只说明"这一轮没拨通"，
/// 而端点会不会恢复是另一件事 —— 失败**不降权**（条目与用户顺序都不动），
/// 只按 [atMs] 参与 [isCooling] 的短期排队（见 [dialOrder]）。
/// 设置页的"通不通"读它；**没有拨号记录就没有结论**，不猜、也不主动探测。
class EndpointAttempt {
  const EndpointAttempt({required this.ok, this.reason, this.atMs});

  /// 这一轮拨通了（WS 已建立；握手还没开始）。
  final bool ok;

  /// 拨不通的原因（`ok = true` 时为 `null`）。
  final String? reason;

  /// 这次拨号发生在哪一刻（毫秒时间戳；`null` = 不知道，**不参与冷却判断**）。
  ///
  /// 没有它就没法回答"这个失败是刚才还是昨天"—— 冷却、以及界面上"这条还能不能试"
  /// 都无从谈起（`core/endpoint.dart` 的 `isCooling` / `dialOrder`）。
  final int? atMs;

  /// **相等性只比结论（`ok` + `reason`），不比 [atMs]**。
  ///
  /// 时间戳回答的是"什么时候说的"，不是"说了什么"：把它算进相等性，
  /// "同一轮退避里重复报同一个失败"就会每次都不相等（界面每几秒重建一次）。
  @override
  bool operator ==(Object other) =>
      other is EndpointAttempt && other.ok == ok && other.reason == reason;

  @override
  int get hashCode => Object.hash(ok, reason);

  @override
  String toString() => 'EndpointAttempt(${ok ? 'ok' : 'fail'}, $reason)';
}

/// 主机是不是"非公网"（回环 / 私网 / CGNAT / link-local / ULA）。
///
/// 明文 `ws://` 只允许这一类；公网必须 `wss`（契约 §2）。
/// 判据从"仅回环"扩到这里的取舍见
/// `.agents/notes/implemented/2026-10-14-endpoint-switching-lan-direct.md`。
///
/// **不碰 `dart:io`**（`core/` 禁它，`verify-platform-boundary.mjs` 会拦），
/// 所以地址分类是手写的；只覆盖协议与部署里真会出现的族。
bool isPrivateOrLoopback(String host) {
  if (host.isEmpty) return false;
  // 主机名只有这一个算非公网（其余一概当公网 —— 宁可严一格）。
  if (host == 'localhost') return true;

  final v4 = _ipv4(host);
  if (v4 != null) return _ipv4IsPrivate(v4);

  // IPv4-mapped（`::ffff:192.168.1.1`）：按**里面的** IPv4 判。
  // 安卓会报这种地址，按前缀判会把它当成公网而拒掉一个其实在私网里的端点。
  final mapped = RegExp(r'^::ffff:(\d+\.\d+\.\d+\.\d+)$').firstMatch(host);
  if (mapped != null) {
    final inner = _ipv4(mapped.group(1)!);
    return inner != null && _ipv4IsPrivate(inner);
  }

  // IPv6 只取前两个字节：我们关心的三个前缀都只看这两位
  //（`fe80::/10` / `fc00::/7`）。**`::1` 例外**：它的前两位是 `00 01`，
  // 前缀法判不出来，所以单独认。
  if (host == '::1' || host == '0:0:0:0:0:0:0:1') return true;

  final v6 = _parseIpv6Prefix(host);
  if (v6 != null) return _ipv6PrefixIsPrivate(v6);

  return false;
}

bool _ipv4IsPrivate(List<int> b) {
  // 回环 127/8
  if (b[0] == 127) return true;
  // 私网 10/8
  if (b[0] == 10) return true;
  // 私网 172.16/12
  if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
  // 私网 192.168/16
  if (b[0] == 192 && b[1] == 168) return true;
  // CGNAT 100.64/10（Tailscale 用它）
  if (b[0] == 100 && b[1] >= 64 && b[1] <= 127) return true;
  // link-local 169.254/16
  if (b[0] == 169 && b[1] == 254) return true;
  return false;
}

/// IPv6 的前两个字节。只够分类，不够寻址 —— 这里只做分类。
///
/// IPv4-mapped **不在这里处理**：它按里面的 IPv4 判（见 [isPrivateOrLoopback]），
/// 而 `::ffff:` 的前两位是 `ff ff`，按前缀判会把私网映射地址当成公网。
(int, int)? _parseIpv6Prefix(String host) {
  if (!host.contains(':')) return null;

  // 取第一段。`::` 开头时第一段是空的，实际前缀从 `::` 后面那段起。
  var head = host;
  if (head.startsWith('::')) {
    head = head.substring(2);
  }
  final firstGroup = head.split(':').first;
  if (firstGroup.isEmpty) return (0, 0);
  final value = int.tryParse(firstGroup, radix: 16);
  if (value == null || value < 0 || value > 0xffff) return null;
  return (value >> 8, value & 0xff);
}

bool _ipv6PrefixIsPrivate((int, int) p) {
  final (hi, lo) = p;
  // 整个 :: 未指定地址（`::` 的前两位是 00 00）
  if (hi == 0 && lo == 0) return true;
  // link-local fe80::/10
  if (hi == 0xfe && (lo & 0xc0) == 0x80) return true;
  // unique-local fc00::/7
  if ((hi & 0xfe) == 0xfc) return true;
  return false;
}
