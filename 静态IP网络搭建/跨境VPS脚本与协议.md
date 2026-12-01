以下针对你列出的 5 种协议做详细稳定性分析：

---

## 协议稳定性对比

| 维度 | **XTLS Reality** | **Trojan** | **VMess WS** | **VLESS WS TLS** | **gRPC Reality** |
|------|:--:|:--:|:--:|:--:|:--:|
| **抗主动探测** | ⭐⭐⭐⭐⭐ | ⭐⭐ | ⭐⭐ | ⭐⭐⭐ | ⭐⭐⭐⭐⭐ |
| **抗封锁** | ⭐⭐⭐⭐⭐ | ⭐⭐ | ⭐⭐ | ⭐⭐⭐ | ⭐⭐⭐⭐ |
| **线路容忍度** | ⭐⭐⭐⭐ | ⭐⭐⭐ | ⭐⭐⭐ | ⭐⭐⭐ | ⭐⭐⭐ |
| **隐蔽性** | ⭐⭐⭐⭐⭐ | ⭐⭐ | ⭐ | ⭐⭐⭐ | ⭐⭐⭐⭐⭐ |
| **长期维护** | ⭐⭐⭐⭐⭐ | ⭐⭐ | ⭐⭐⭐ | ⭐⭐⭐ | ⭐⭐⭐⭐ |
| **客户端兼容** | ⭐⭐⭐ | ⭐⭐⭐⭐ | ⭐⭐⭐⭐⭐ | ⭐⭐⭐ | ⭐⭐ |
| **综合** | **4.5** | **2.2** | **2.5** | **3.0** | **3.8** |

---

### XTLS Reality

**XTLS 是"真实 TLS"的缩写，核心思想是"不加密已经加密的流量"。**

```
普通代理:  客户端 → 加密 → 代理 → 解密 → 再加密TLS → 目标
XTLS:      客户端 → 加密 (仅握手) → 代理 → 直通TLS → 目标 (中间不拆包)
```

| 优势 | 劣势 |
|------|------|
| 流量指纹 = 访问真实网站，几乎无法从外部区分 | 需要挑选合适的 Reality 目标站点（非国内 CDN、TLS 1.3） |
| XTLS Vision 流控解决了 TLS in TLS 的时序特征问题 | XTLS 只支持 VLESS，不支持 VMess |
| 双重代理内核支持（Xray + sing-box） | 目标站点一旦被墙，节点跟着挂 |

**稳定性判断：当前天花板。** GFW 要封 Reality 等同于封整个互联网上的随机 TLS 站点，成本极高。唯一的理论攻击面是主动探测（伪装成客户端向你的 IP 发起 Reality 握手），但目前未见规模化部署。

---

### Trojan

```
设计思路: 代理流量伪装成 HTTPS 访问网页
实现方式: TLS 握手 → HTTP GET / 伪造路径 → 密码验证 → 代理隧道
```

| 优势 | 劣势 |
|------|------|
| 密码验证藏在 HTTP 请求路径里，首次握手与正常 HTTPS 无异 | **2021 年 GFW 已实现主动探测**：发送伪造 Trojan 请求，根据响应判断是否为 Trojan 节点 |
| 客户端生态成熟（Shadowrocket、Clash 全系支持） | 协议已停更，不再有安全补丁 |
| 部署简单，caddy/nginx 前置即可 | 没有流控优化，TLS in TLS 特征可被时序分析 |

**稳定性判断：已被淘汰。** 2021 年 GFW 的主动探测机制至今仍在运行，Trojan 节点存活周期通常不到 1 周。除非你的 IP 从未被扫描过（极小概率），否则不推荐新部署。

---

### VMess WS (无 TLS)

```
传输链: VMess 加密 → WebSocket 帧 → 明文 HTTP → 服务器
```

| 优势 | 劣势 |
|------|------|
| 免证书、免域名，部署成本为零 | **明文传输，GFW 直接看到 VMess 握手特征** |
| 客户端兼容性最广，连远古客户端都支持 | WebSocket 帧头 + VMess 加密体组合是唯一指纹 |
| WebSocket 可穿 CDN（但 CDN 端也是明文） | 2020 年 GFW 已能精确识别并阻断 VMess 明文 WS |

**稳定性判断：基本等于裸奔。** 无 TLS 的 VMess WS 在 2020 年后存活率极低。唯一的使用场景是内网转发（如家庭宽带内部代理），公网部署强烈不推荐。如果你看到这个选项出现在脚本里，那是为了内网、CDN 回源等特殊场景保留的。

---

### VLESS WS TLS

```
传输链: VLESS (无内层加密) → WebSocket → TLS → 服务器
对比VMess: 去掉了内层加密，完全依赖外层 TLS 保护
```

| 优势 | 劣势 |
|------|------|
| 比 VMess 更轻量，没有多余的加密层（TLS 已提供） | 仍需域名 + 证书，部署成本比 Reality 高 |
| WebSocket 兼容所有 CDN，套 Cloudflare 后稳定性暴增 | 不套 CDN 时，TLS 证书 = 域名暴露 = 可被墙 |
| 客户端兼容性接近 VMess | 没有 Reality 的"偷指纹"能力，TLS 指纹是服务器的 |

**稳定性判断：套 CDN 很稳，裸跑一般。**

- **套 CDN（Cloudflare/Argo）：** ⭐⭐⭐⭐ CDN IP 是共享的，GFW 几乎不会封锁。延迟 100-300ms 的代价换稳定。
- **裸跑（直连 VPS IP）：** ⭐⭐⭐ 域名可被识别，TLS 指纹可被探测。比 Reality 弱一个档次。

---

### gRPC Reality

```
传输链: VLESS → gRPC over HTTP/2 → Reality TLS → 服务器
gRPC = Google 的 RPC 框架，底层 HTTP/2
```

| 优势 | 劣势 |
|------|------|
| gRPC 流量 = Google 内部通信，对 DPI 来说非常正常 | 客户端支持有限（仅 V2rayN、Nekobox 等少数） |
| HTTP/2 多路复用，比 WebSocket 效率高 | iOS 端几乎没有可用客户端 |
| Reality 加持下，流量指纹 = 真实 gRPC 服务 | gRPC over HTTP/2 在 CDN 支持差（Cloudflare 默认不转发 HTTP/2 回源） |

**稳定性判断：协议本身很稳，但生态太窄。** gRPC + Reality 的组合在隐蔽性上不输纯 VLESS Reality，但由于客户端支持少、CDN 兼容差，实际使用者不多。如果你想追求极致隐蔽且只用桌面端，可以一试；如果需要全平台兼容，不推荐作为主力。

---

## 五者横向稳定性排名

```
XTLS Reality    ████████████████████  最高
gRPC Reality    ████████████████      很好但生态窄
VLESS WS TLS    ████████████          套CDN稳/裸跑一般
Trojan          ██████                已淘汰
VMess WS (裸)   ████                  基本裸奔
```

---

你提到还有几种协议没列出来——把名称贴过来，我接着分析。
---

## 客户端兼容性

| 客户端 | 平台 | XTLS Reality | Trojan | VMess WS | VLESS WS TLS | gRPC Reality |
|--------|:--:|:--:|:--:|:--:|:--:|:--:|
| [**V2rayN**](https://github.com/2dust/v2rayN) | Windows | ✅ | ✅ | ✅ | ✅ | ✅ |
| [**Nekobox**](https://github.com/MatsuriDayo/NekoBoxForAndroid) | Android | ✅ | ✅ | ✅ | ✅ | ✅ |
| [**v2rayNG**](https://github.com/2dust/v2rayNG) | Android | ✅ | ✅ | ✅ | ✅ | ⚠️ 有限 |
| [**Shadowrocket**](https://apps.apple.com/app/shadowrocket/id932747118) | iOS | ✅ | ✅ | ✅ | ✅ | ❌ |
| [**Streisand**](https://apps.apple.com/app/streisand/id6450534064) | iOS | ✅ | ✅ | ✅ | ✅ | ❌ |
| [**Sing-box**](https://github.com/SagerNet/sing-box) | 全平台 | ✅ | ✅ | ✅ | ✅ | ⚠️ 需自编译 |
| [**Clash Verge / Mihomo**](https://github.com/MetaCubeX/mihomo) | 跨平台 | ✅ | ✅ | ✅ | ✅ | ❌ |
| [**Hiddify**](https://github.com/hiddify/hiddify-next) | 跨平台 | ✅ | ✅ | ✅ | ✅ | ❌ |
| [**FoXray**](https://github.com/TheFoxFoxy/FoXray) | Android | ✅ | ✅ | ✅ | ✅ | ✅ |
| [**OneXray**](https://apps.apple.com/app/onexray/id6738083562) | iOS | ✅ | ✅ | ✅ | ✅ | ❌ |

> **gRPC Reality 客户端数量最少**，仅 V2rayN / Nekobox / FoXray 全功能支持。iOS 端全灭，Clash/Mihomo 生态也不支持。这是它虽然理论上很稳但实际普及率低的核心原因。

---

## VPS 服务端脚本支持

| 脚本 | XTLS Reality | Trojan | VMess WS | VLESS WS TLS | gRPC Reality |
|------|:--:|:--:|:--:|:--:|:--:|
| [**mack-a/v2ray-agent**](https://github.com/mack-a/v2ray-agent) | ✅ | ✅ | ✅ | ✅ | ✅ |
| [**fscarmen/sing-box**](https://github.com/fscarmen/sing-box) | ✅ | ✅ | ✅ | ✅ | ✅ |
| [**yonggekkk/argosbx**](https://github.com/yonggekkk/argosbx) | ✅ (双模式) | ❌ | ✅ | ✅ (vision-enc) | ❌ |

---

## 全量矩阵（协议 → 脚本 × 客户端）

| 协议 | 脚本覆盖 | 客户端覆盖 | 总评 |
|------|:--:|:--:|------|
| **XTLS Reality** | 3/3 ✅ | 10/11 | **全栈通吃，无可争议的第一选择** |
| **Trojan** | 2/3 | 11/11 | 客户端全支持但已淘汰，脚本愿意带是惯性 |
| **VMess WS** | 3/3 | 11/11 | 兼容性之王，但安全性垫底 |
| **VLESS WS TLS** | 3/3 | 11/11 | 全栈通吃，稳定性取决于是否套 CDN |
| **gRPC Reality** | 2/3 | 3/11 | 协议优秀但生态狭窄，仅桌面端可用 |

---

## 一句话选型建议

```
全平台通用:    XTLS Reality (主力) + VLESS WS TLS + CDN (备用)
仅桌面端:      XTLS Reality (主力) + gRPC Reality (备胎)
iOS 优先:      XTLS Reality (唯一解，别碰 Trojan)
脚本推荐:      fscarmen/sing-box — 5种协议全覆盖且最新维护
```
