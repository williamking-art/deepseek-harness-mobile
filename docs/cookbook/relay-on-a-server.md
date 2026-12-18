# 在服务器上跑中转（Docker + 公网 wss）

把中转放到一台有公网地址的机器上，手机在**任何网络**下都能连到家里的电脑。
中转只转发与记账，不存会话内容（契约 §2 / §12）。

> **先决条件**：这台服务器有公网 IP；**有域名**就走 §4 的 TLS（推荐）。只有 IP、没证书时按 §3.1 的明文路径先跑（两处开关要显式打开）。
> 手机对**非私网**地址强制 `wss://`（`app/lib/core/endpoint.dart` 的
> `isPrivateOrLoopback`），所以公网必须有 TLS；中转自己不终结 TLS。

## 1. 签发一个连接器令牌（在本机仓库根执行）

令牌是明文，只出现一次；配置里存的是 `sha256(令牌)` 的十六进制。

```pwsh
node -e "console.log(require('node:crypto').randomBytes(32).toString('base64url'))"
# 把输出记下来（下面叫 <TOKEN>），再算摘要：
node -e "console.log(require('node:crypto').createHash('sha256').update(process.argv[1],'utf8').digest('hex'))" '<TOKEN>'
```

**验证**：第二行输出 64 位十六进制。

## 2. 写配置文件（服务器上）

```json
{
  "port": 8787,
  "host": "0.0.0.0",
  "tokens": [
    { "kind": "connector", "id": "home-pc", "hash": "<上一步的摘要>" }
  ],
  "rateLimit": { "capacity": 60, "refillPerSecond": 6 }
}
```

放到服务器上的 `relay/relay.config.json`（与 compose 同目录）。**它不进镜像**
（根 `.dockerignore` 挡着），因为它是这台机器的凭据表。

## 3. 起服务

```bash
# 服务器上，仓库根
cd relay
docker compose up -d --build
docker compose ps        # 等 (healthy)
docker compose logs -f relay
```

**验证（三条都要）**：

```bash
# ① 容器在听，且日志里是配置里的端口
docker compose logs relay | tail -3          # 期望：中转已监听 ws://0.0.0.0:8787（摘要表 1 条）
# ② HTTP 面活着（普通 GET 被拒 = 它在应答）
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8787/     # 期望：405
# ③ 连接器令牌能升级、错令牌不能
node -e "const W=require('ws');const w=new W('ws://127.0.0.1:8787/ws/connector',{headers:{authorization:'Bearer <TOKEN>'}});w.on('open',()=>{console.log('ok');process.exit(0)});w.on('unexpected-response',(_,r)=>{console.log('status',r.statusCode);process.exit(1)})"
```

## 3.1 只有公网 IP、还没有域名时（明文，可先用）

优先使用 WSS。公网明文连接会暴露流量元数据、配对候选信息和换票时的设备令牌。
握手后的业务内容由端到端加密保护。使用公网明文需要手机用户确认和连接器显式配置。

1. **配置里 `host` 必须是 `0.0.0.0`**（示例文件给的是 `127.0.0.1`，容器里那样映射出去连不上）。
2. **令牌在容器里签**（不用手算 sha256，摘要会自动写回挂载的配置）：
   ```bash
   docker compose run --rm relay \
     node src/main.ts --config /config/relay.config.json --issue-token connector home-pc
     # 同一个人的第二台电脑：加 --owner，限流按人共用一个桶（不配则按连接器各算各的）
     node src/main.ts --config /config/relay.config.json --issue-token connector office-pc --owner alice
   ```
   输出里那串令牌只出现一次，交给电脑侧。
3. **连接器**：在这台电脑的 DSH 里打开「手机」面板 →「连接」卡，地址填
   `ws://<公网IP>:8787/ws/connector`、勾上「允许公网明文 ws://」，保存即可（**不用重启 DSH**，
   通道会自动重连）。也可以改 `cordis.patch.yml` 的 `relayUrl` + `allowInsecurePublic: true`
   （`allowInsecureLocal` 只管非公网）后重启。
4. **令牌**进 DSH 凭据：`dsh-mobile-connector/relay-connector` 那条记录的 `payload.token`。
5. **手机**：扫码后先核对弹窗中的 `ws://<公网IP>:8787`，接受风险才点「允许并连接」。
   再核对电脑身份，点「确认并配对」。手机收到回执后保存凭据和公网明文中转偏好
   `net.allow_plaintext_public`。看到「配对成功」后点「完成」启动正式连接。
6. **验收**：手机关 WiFi 只留移动数据，App 仍显示「已连接」（= 走的是公网中转）。
7. 上云安全组要放行该端口（例：TCP 8787）；以后有域名/证书时按第 4 步换成 `wss://`。

## 4. 打开 TLS（有域名时）

**先解决镜像**：国内服务器直连 Docker Hub 是 `dial tcp ...: i/o timeout`。用**云厂商的官方加速**拉下来
再打回本地标签，**不要用来源不明的第三方反代**（2026-10-31 在华为云 ECS 实测，`docker.1panel.live` 直接超时）：

```bash
# 华为云 ECS（SWR 官方加速；其它区域把 cn-north-4 换成本地区域）
docker pull swr.cn-north-4.myhuaweicloud.com/ddn-k8s/docker.io/library/caddy:2-alpine
docker tag  swr.cn-north-4.myhuaweicloud.com/ddn-k8s/docker.io/library/caddy:2-alpine caddy:2-alpine
# 阿里云：docker pull <加速器ID>.mirror.aliyuncs.com/library/caddy:2-alpine
```

打好本地标签后，compose 里的 `image: caddy:2-alpine` 不必再去公网拉。

```bash
cd relay
cp Caddyfile.example Caddyfile     # 把 relay.example.com 换成你的域名
# 在 docker-compose.yml 里取消 caddy 那段与 volumes 的注释
docker compose up -d caddy
```

**验证**：`curl -s -o /dev/null -w '%{http_code}\n' https://relay.example.com/` → `405`
（与第 3 步同一条：HTTP 面在应答），且 `https` 证书链有效。

### 4.1 证书源：能连 Let's Encrypt 就用上面的自动签发，连不上就换 ZeroSSL

Caddy 内置 ACME 默认走 Let's Encrypt。**国内机器出站到
`acme-v02.api.letsencrypt.org` 会 `i/o timeout`**（2026-10-31 华为云 ECS 实测；
同机器到 `acme.zerossl.com` 正常，`api.buypass.com` 也不通）。此时 Caddy 日志是
`could not get certificate from issuer ... i/o timeout`，且会每 60 秒重试一次。

改用 `acme.sh` + ZeroSSL（**ZeroSSL 只支持 `http-01` / `dns-01`，不支持 `tls-alpn-01`**，
所以安全组要放行 **80**；证书签发后 80 只做验证与续期，Caddy 会把它的请求 308 跳 443）：

```bash
git clone --depth 1 https://gitee.com/neilpang/acme.sh.git /opt/acme.sh   # github 常不通，用 gitee 镜像
cd /opt/acme.sh
./acme.sh --register-account -m you@example.com --server zerossl      # 自动注册并取 EAB
./acme.sh --issue -d relay.example.com --standalone --server zerossl --keylength ec-256
docker compose -f /opt/dsh-mobile-relay/relay/docker-compose.yml stop caddy   # 让出 80
```

把证书装到 `/opt/dsh-mobile-relay/relay/certs/`，并让续期自动停/起 Caddy：

```bash
cd /opt/dsh-mobile-relay/relay && mkdir -p certs
/opt/acme.sh/acme.sh --install-cert -d relay.example.com --ecc \
  --key-file /opt/dsh-mobile-relay/relay/certs/key.pem \
  --fullchain-file /opt/dsh-mobile-relay/relay/certs/fullchain.pem \
  --pre-hook  "docker compose -f /opt/dsh-mobile-relay/relay/docker-compose.yml stop caddy" \
  --post-hook "docker compose -f /opt/dsh-mobile-relay/relay/docker-compose.yml start caddy" \
  --reloadcmd "docker exec relay-caddy-1 caddy reload --config /etc/caddy/Caddyfile"
```

Caddyfile 改成用这张证书（`tls` 指到挂载进来的文件），compose 的 caddy 段加一行只读挂载：

```yaml
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - ./certs:/etc/caddy/certs:ro
```

```
relay.example.com {
	encode gzip
	tls /etc/caddy/certs/fullchain.pem /etc/caddy/certs/key.pem
	reverse_proxy relay:8787
}
```

```bash
docker compose up -d caddy
```

**验证**：`curl -s -o /dev/null -w '%{http_code}\n' https://relay.example.com/` → `405`；
握手能验到证书链（`echo | openssl s_client -connect relay.example.com:443 -servername relay.example.com`）。
WebSocket 升级也要验，否则 `wss://` 看着通、实际断：

```bash
node -e "const W=require('ws');const w=new W('wss://relay.example.com/ws/connector',{headers:{authorization:'Bearer bogus'}});w.on('unexpected-response',(q,r)=>{console.log('status',r.statusCode);process.exit(0)});w.on('open',()=>{console.log('意外: 假令牌也通了');process.exit(0)});w.on('error',e=>{console.log('err',e.message);process.exit(0)})"
```

期望 `status 401`（或 403）：说明 **TLS + 升级 + 令牌校验**三段都通。

### 4.2 收口：TLS 通了就把 8787 关回本机

Caddy 起来后 8787 仍对公网明文开放，而连接器令牌是 `Authorization: Bearer` ——
链路上任何人都能拿到它并向中转冒名报名册。

```yaml
    ports:
      - "127.0.0.1:8787:8787"
```

```bash
docker compose up -d relay     # 只重建中转
```

**验证**：从**外网**测 `<域名>:8787` 不再通；`https://<域名>/` 仍是 `405`。

## 5. 让电脑侧连过来

在电脑的 DSH 里打开「手机」面板 →「连接」卡：地址、直连端口、令牌都在那里改，
保存后通道自动重连。等价的配置文件写法（profile 的 `cordis.patch.yml`）：

```yaml
- id: dsh-mobile-connector
  config:
    relayUrl: wss://relay.example.com/ws/connector
    relayTokenRef: relay-connector      # 这个 ref 指向 <TOKEN>（DSH 凭据面）
    listenPort: 8790                    # 局域网直连仍然保留，回家自动走直连
    listenHost: 0.0.0.0
```

**验证**：中转日志出现 `连接器 home-pc 控制面已连接`；
`GET /api/dsh-mobile/status` 的 `relayUrl` 是**拨号地址**（`wss://…`），
而配对载荷里的 `relay` 就是同一个域名（`relayHintFor` 对域名原样返回）。

## 6. 手机重新配对

公网地址变了，旧的配对载荷作废：在电脑上出码，手机扫/粘贴。

**验证（这条是公网的核心判据）**：手机**关掉 WiFi 只留移动数据**，
App 仍显示「已连接」，且能在会话里收到新消息 ——
说明走的是 `wss://relay.example.com` 而不是局域网直连。

## 6.5 上线前的四道闸（容器不会拖垮宿主）

容器的隔离只覆盖进程，不覆盖**端口、磁盘、内存、重启循环**。`relay/docker-compose.yml`
的四项按"炸了也只在容器里"配好：

| 闸 | 配置 | 不配会怎样 |
|---|---|---|
| 重启循环 | `restart: on-failure:5` | 配置写错时容器**每次都立刻退**，`unless-stopped` 把它变成永远重启：刷日志、吃 CPU |
| 日志封顶 | `logging: json-file, max-size 10m, max-file 3` | 默认无上限，被刷的端口把宿主磁盘写满（最常见的拖垮方式） |
| 资源上限 | `mem_limit: 256m`、`cpus: 1.0` | 泄漏或洪水先在宿主上表现出来（OOM 杀别人） |
| 端口暴露 | 公网绑 `127.0.0.1:8787:8787` + Caddy | `8787:8787` 明文挂公网：链路上任何人可读到连接器令牌，拿到就能替这台电脑报名册 |

**验收**：`docker compose config -q` 无输出；`docker compose up -d` 后 `docker compose ps`
是 `(healthy)`；`docker stats --no-stream` 里中转的 MEM USAGE 远低于上限。

## 6.6 更新镜像（两端版本要对齐）

```bash
cd ~/dsh-mobile            # 服务器上的仓库目录
git pull                   # 取到中转侧的新代码
docker compose -f relay/docker-compose.yml build relay
docker compose -f relay/docker-compose.yml up -d relay
docker compose -f relay/docker-compose.yml logs --tail 3 relay   # 期望：中转已监听 ws://0.0.0.0:8787（摘要表 N 条）
```

- **`relay.config.json` 是挂载的**（不进镜像），重建不会丢令牌摘要；`N` 条应与更新前一致。
- **重启会断开所有手机**：它们退避后自动换票重连；连接器重连后重放名册，`serving` 恢复。
- **连接器要先于或同时更新**：中转的控制面要求 `?id=<connectorId>`，旧连接器不带它就 403
  （`docs/subsystems/connector-and-relay.md` §1.6）。

## 6.7 管理面板（中转自带，服务器上直接看）

![中转控制台](../../assets/console.png)

中转自己提供一页只读+可管的面板：在线连接器（id / 人 / 连接时长 / 最后心跳）、
活跃通道（电脑 / 设备 / 用途 / 已转发字节）、按人额度、名册行数、令牌清单；
能改某人额度、重置用量、断开连接、吊销/恢复令牌；要彻底抹掉一条弃用身份，先吊销、再删除（活跃令牌不给删）。**没有独立的端口** —— 它挂在
中转同一个 `host:port` 的 `/admin` 下，所以安全组不用多开、反代不用多配。

1. **签一个管理令牌**（在容器里，摘要写回挂载的配置；明文只出现一次）：

   ```bash
   docker compose run --rm relay \
     node src/main.ts --config /config/relay.config.json --issue-admin ops
   ```

   输出里那串令牌存进密码管理器。配置里只会出现 `"admin": { "id": "ops", "hash": "…" }`。

2. **重启中转**让新配置生效（`docker compose up -d relay`），然后打开：

   - 有域名：`https://relay.example.com/admin`
   - 只有公网 IP：`http://<公网IP>:8787/admin`

3. **验证**（三条都要）：

   ```bash
   curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8787/admin          # 401
   curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer <CLI令牌>" http://127.0.0.1:8787/admin   # 200
   curl -s -H "Authorization: Bearer <CLI令牌>" http://127.0.0.1:8787/admin/api/state   # JSON：connectors/channels/quota/...
   ```

   4. **两个不要**：
   - 不要在**明文**（`http://`）路径上长期用面板：管理令牌和连接器令牌是同一个暴露面，
     链路上可读；有域名就放到 Caddy 后面（TLS 由它终结，面板自动跟着上）。
   - 不要在面板写配置的同时跑 `--issue-token` / `--revoke-token`：两个进程整份重写
     同一个 `relay.config.json`，后写的会覆盖先写的。串行操作。

   **默认不限制任何人**：中转一直在记账（面板能看到用量），但没人有上限，也就没人会被挡。
   要给某人设上限，就在面板那一行点「设上限」填字节数（会写回配置的 `quota.owners`）；
   点「改上限」留空 = 取消上限。面板写的是**按人**的上限；按连接器主体的临时覆盖
   只在本进程有效（配置里没有这一格），重启即回到"不限"。

## 6.8 账号模式（注册登录 + 按人限额）

公开中转要挡住匿名占用时开这一档。**它和 §6.7 的 break-glass 管理令牌不是二选一**:账号用于日常,令牌用于救急。

1. **配置**（`relay.config.json`，与 `tokens` 同级）:

   ```json
   {
     "connectorAuth": "required",
     "auth": {
       "mode": "accounts",
       "baseUrl": "https://relay.example.com",
       "registration": { "mode": "open", "requireEmailVerification": true, "emailDomains": ["qq.com"] },
       "limits": { "defaultMaxConnectors": 2, "defaultQuotaBytes": 5368709120 },
       "adminEmails": ["you@qq.com"],
       "trustProxy": true,
       "smtp": {
         "host": "send.ahasend.com", "port": 587, "starttls": true,
         "user": "<SMTP 用户名>", "pass": "env:RELAY_SMTP_PASS",
         "from": "noreply@<AhaSend 已校验域名>", "fromName": "DSH 中转"
       }
     }
   }
   ```

   `connectorAuth` 必须是 `required` —— 同时开着 `open` 会**拒绝启动**（否则登录只是装饰，匿名仍能兑换令牌）。

2. **先验 SMTP，再起服务**（不读账号库、不起监听）:

   ```bash
   docker compose run --rm relay \
     node src/main.ts --config /config/relay.config.json --check-smtp --to you@qq.com
   ```

   期望：`SMTP 自检已把邮件交给 send.ahasend.com:587`。`from` 的域名必须已在 AhaSend 校验；
   未校验会回 `556 Invalid account. Tenant or Domain not found`。

3. **起服务并注册**:

   ```bash
   docker compose up -d relay
   ```

   打开 `https://relay.example.com/register`，用 QQ 邮箱收验证码注册。第一个管理员：
   在服务器上执行（**不要把密码放命令行**）:

   ```bash
   docker compose run --rm relay \
     node src/main.ts --config /config/relay.config.json --promote you@qq.com
   ```

   然后用该账号登录 `/login`，再打开 `/admin`（账号会话会自动识别；break-glass 令牌仍可用）。

4. **添加电脑**:`/console` →「添加电脑」→ 复制只显示一次的令牌 → 电脑的 DSH「手机 → 连接」粘贴。
   `relayTokenRef` 空着时按默认格 `relay-connector` 读写，不用先改配置。第一次连上时中转把令牌绑定到该电脑的 `pcId`；
   之后换电脑必须新建令牌或先「重置绑定」。

5. **数据卷**：compose 必须挂 `./data:/config/data`（整目录，不要单文件）——SQLite 的 WAL 会生成
   `relay.db-wal` / `relay.db-shm`。备份用停容器后复制 `data/`，或 `sqlite3 data/relay.db ".backup ..."`。

6. **反代**：Caddy 必须保留 Host，并建议覆盖 `X-Real-IP`（见 `Caddyfile.example`）。否则登录/发码
   的按 IP 限流会把所有客户端塌成一个地址。

7. **验证**：

   ```bash
   curl -s https://relay.example.com/api/auth/config          # registration.mode / emailDomains
   curl -s -o /dev/null -w '%{http_code}\n' https://relay.example.com/console   # 302（未登录）
   docker compose logs relay | tail -3                        # 账号 N 个（注册 open，只限 @qq.com）
   ```

**默认两台电脑、5 GiB/月**：在 `/admin` 的「用户」分区逐人改；降低电脑上限不踢已有电脑，要立刻收线用「停用」。

## 7. 已知边界

- **中转重启会清空设备名册**：手机换票先拿到 401，但**这不是终态** —— 名册是电脑侧在
  每次连上中转时重放上去的，电脑重连即补，手机退避重试会自动恢复（不会清凭据）。
  电脑侧确认不认这台设备时才以关闭码 4003 + `protocol/not-paired` 明说。
- **单实例**：不做多实例与状态同步（范围决定）。
- **速率限制**：匿名那一跳按来源地址分桶，已认证的按身份（见 `docs/subsystems/pairing-v2.md`）。

## 8. 本机容器验证（2026-10-21，无公网服务器时的替代证据）

没有服务器时，**容器这一段仍能端到端验掉**，只有"真实互联网穿越"验不了。
本机实测（`docker run` + 容器配置，摘要来自 `.credentials.yaml` 的 `relay-connector` 令牌）：

| 判据 | 结果 |
|---|---|
| 镜像构建 + `docker inspect` 健康检查 | 过（`healthy`） |
| `GET /` → **405**（HTTP 面在应答） | 过 |
| `WS /ws/connector` 无令牌 / 错令牌 → **401**、对令牌 → 升级 | 过 |
| 连接器注册：容器日志出现「连接器 home-pc 控制面已连接」 | 过 |
| **容器承载真流量**：手机重新配对 → 会话列表 → 发一句 → 收到模型回复 | 过（配对走 `ws://127.0.0.1:8787/ws/connector` + `adb reverse tcp:8787`；容器内 `netstat` 同时有连接器与手机的 established） |
| 公网：关 WiFi 只留移动数据仍「已连接」 | **未验（无服务器）** |

**一个 Windows 本机的坑（与服务器部署无关）**：Docker Desktop 把 `-p 8787:8787` 发布到
宿主机后，**局域网侧连不上** —— Windows 防火墙的入站放行规则只覆盖了 `node.exe`
（上一轮 node 中转因此能通），`com.docker.backend` 没有放行规则，而 `WLAN 2` 的网络类别是
`Public`。判据：手机 `curl http://<PC 局域网 IP>:8787/` 超时，宿主 `curl 127.0.0.1:8787` 回 405。
绕过办法（不改防火墙）：`adb reverse tcp:8787 tcp:8787` + 配对载荷里的 `relay` 写成
`ws://127.0.0.1:8787/ws/connector`（手机拨自己的回环，经 USB 到宿主）。
服务器上没有这道防火墙，公网部署不需要这个绕法。

