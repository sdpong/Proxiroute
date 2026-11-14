# ProxiRoute 安卓版 M1 垂直切片报告

日期：2026-11-14
版本：`0.2.0-gateway`（`app/build/outputs/apk/debug/app-debug.apk`）
构建组合：AGP 8.3.0 + Kotlin 1.9.0 + Gradle 8.4 + Compose BOM 2023.10.01 + compileSdk 34
上一份：M0 结论报告（能力探针，见 `M0-REPORT.md`）

## 一句话结论

**安卓版分流网关的数据面，在模拟器上端到端跑通了。** 手机自己发起的 TCP 连接被隧道接管，
按规则决策后由指定卡出站，响应原路送回；公网 HTTP 拿到 `200 OK`（18141 字节完整落地），
DNS 解析正常。

过程中挖出并修掉**两个让握手永远不成立的真 bug**：TCP/UDP 校验和的伪首部字节序错了，
客户端的 TCP 选项没有回带。其中校验和那个是靠**抓真机报文**才定位的，
现在已经用内核自己发的 SYN 固化成回归测试。

## 这次做出来的东西

M0 证明了「架得起来」，M1 是「跑得通」。新增 2976 行，分五块：

| 层 | 位置 | 行数 | 做什么 |
|---|---|---|---|
| 包层 | `packet/` | 584 | IP/TCP/UDP 解析与构造、校验和、TCP 选项 |
| 数据面 | `core/` | 1576 | TCP 流状态机、UDP 流、流表、出口绑定、网关服务 |
| 决策 | `engine/` | 560 | macOS 版规则引擎的 Kotlin 移植（逐行差分验证） |
| 界面 | `ui/GatewaySection.kt` | 256 | 网关开关、出口卡选择、规则编辑、连接表、日志 |
| 测试 | `src/test/` | — | 39 个 JVM 单测，全绿 |

### 数据面是怎么走完一条流的

```
App 发起的连接
   ↓  被 VpnService 全量接管
隧道读到一个 IP 包 → 拆出流
   ↓  问系统这条连接是谁的（getConnectionOwnerUid 反射）
规则引擎读规则 → 决定直连 / 代理 / 拦截
   ↓  出站 socket 用 Network.bindSocket() 绑到指定卡
真实 socket 出网（源地址是那张卡的地址，不是隧道地址）
   ↓  回包
用户态 TCP 栈重写序号 → 原路送回隧道 → 客户端收到
```

用户态 TCP 栈是 M1 最重的一块：安卓没有 root，没有透明代理的替代方案，
所以隧道必须自己应答握手、自己算序号、自己收 FIN/RST。参照 Linux 版 `pb_relay.c` 写的。

## 端到端实测（模拟器）

环境：AVD `probe34`（API 34 / google_apis / arm64-v8a），隧道 `tun0` = `10.77.0.2/32` + `fd00:77::2/128`，MTU 1500。

### 客户端用系统自己的 TCP 栈发真实 HTTP 请求

```bash
adb shell "printf 'GET / HTTP/1.0\r\nHost: www.baidu.com\r\nConnection: close\r\n\r\n' \
  | toybox nc -w 12 180.101.51.73 80"
```

```
HTTP/1.0 200 OK
Accept-Ranges: bytes
Cache-Control: no-cache
Content-Length: 17143
Content-Type: text/html
Server: BWS/1.1
Set-Cookie: BAIDUID=A7514E3D37AE90901C847782D0913310:FG=1; ...
```

响应体 18141 字节完整落地（17143 + 头），不是只回了个头。
隧道侧同时记着：

```
归属：uid=0 包=uid:0                     ← 客户端是 shell 的 nc
出口：直连，走卡 null
出口绑好了：437197393933                  ← 绑到了 CELLULAR 那张网
出口要连 180.101.51.73:80
出口连上了 180.101.51.73:80 本地=10.0.2.16 ← 源地址是 eth0 的地址，不是隧道地址
握手答了：180.101.51.73:80
```

### DNS（UDP）经隧道解析

```bash
adb shell "ping -c 2 -W 3 www.baidu.com"
PING www.a.shifen.com (180.101.49.44) 56(84) bytes of data.
```

域名解析对了（180.101.49.44 是百度真实地址），说明 UDP 通路也通。
`ping` 本身 100% 丢包 —— **ICMP 不在 M1 的实现范围里**，隧道只处理 TCP 和 UDP，
这是已知缺口，不是 bug。

### 抓包证据

`tcpdump -i tun0 -X` 抓到的握手（客户端 SYN 与我们回的 SYN-ACK）：

```
客户端 SYN                                       我们回的 SYN-ACK
4500 003c 16fc 4000 4006 31c3 0a4d 0002        4500 003c 0000 4000 4006 48bf b465 3349
b465 3349 b2b2 0050 5457 d026 0000 0000        0a4d 0002 0050 b2b2 d23b 6157 5457 d027
a002 ffff 14ff 0000 0204 05b4 0402 080a        a012 ffff d308 0000 0204 05b4 0402 080a
4db9 1bcb 0000 0000 0103 0306                 d766 0a18 4db9 1bcb 0303 0601
```

- 源地址 = 客户端要访问的地址，目的地址 = 隧道地址（客户端只认这个）
- `a012` → 数据偏移 10 → 头长 40 字节，选项在位
- `12` → SYN+ACK；ack = 客户端 seq + 1
- 选项原样回带：`mss 1460, sackOK, TS val/TSecr`（TSecr = 客户端的 TSval `4db91bcb`）、`wscale 6`
- 校验和：客户端 SYN 折成 0，我们的 SYN-ACK 也折成 0

## 挖出来的两个 bug

### 一、校验和的伪首部字节序（最贵的一个）

`InternetChecksum.ofTransport()` 把「协议号 + 包长度」打包进了**同一个 16 位字**：

```kotlin
// 错的
total += (protocol and 0xFF) or ((transportLength and 0xFFFF) shl 8)
// 对的：零字与协议号是一个字，长度是下一个字
total += protocol and 0xFF
total += transportLength and 0xFFFF
```

差值恰好是 `0x27d8` —— 和抓包里 SYN-ACK 校验和「应该折成 0、实际折成 0x27d8」完全对上。

后果：内核把我们的 SYN-ACK 当成坏包丢掉，客户端不停重传 SYN，握手永远不成立。
**这个 bug 从第一天就在**（TCP 和 UDP 都中招），但被一个假阳性盖住了：

> 之前用 `10.0.2.15:9999`（模拟器 eth0 自己的地址）做闭环测试，看着是通的，
> 其实内核走了**本地路由**，流量根本没进隧道。改用公网地址才暴露。

现在用**内核自己发的那条 SYN**（上面的抓包字节）做回归测试：
「带内核校验和的包，折起来必须是 0」「我们写出来的校验和，必须和内核写的一样」。

### 二、客户端的 TCP 选项没有回带

真实客户端的 SYN 带 `mss / sackOK / TS / wscale`，我们原来回的 SYN-ACK **一个选项都不带**。
带时间戳的连接里，选项缺失会被当成可疑，握手就废了。
现在客户端要什么我们就回什么（`TcpOptions.answer`），时间戳换成我们的时钟 + 回显对方的时钟，
之后的每个包都继续带时间戳。

### 三、顺带记一条：单测要能独立算账

原来的「TCP 校验和」测试用 `ofTransport` 去验 `ofTransport` 写出来的包 ——
自己验自己，**错得一致就查不出来**。现在这条测试改成拿内核的真实报文当标尺。

## 测试

39 个 JVM 单测，全绿：

| 测试类 | 用例 | 验什么 |
|---|---|---|
| `InternetChecksumTest` | 5 | 校验和（含内核真实报文当标尺） |
| `PacketTest` | 7 | IP/TCP/UDP 构造与回读、IPv6 |
| `TcpOptionsTest` | 4 | 选项解析、回带、头长与填充 |
| `TcpFlowTest` | 3 | 端到端 TCP（真 ServerSocket）、连不上时立刻 RST、选项回带 |
| `ProxyRuleEngineTest` | 18 | 规则引擎语义 |
| `EngineParityTest` | 2 | **与 Swift 原版 173 例逐行差分，零差异** |

差分的做法：拿 macOS 原版 `ProxyRuleEngine.swift` 用 `swiftc` 跑出 173 行输出，
固化成 `src/test/resources/engine-swift-reference.txt`，Kotlin 版逐行比对。
规则在两个平台上只允许有一处语义差别（macOS 跳过带程序的规则，安卓相反，
因为隧道里的流量本来就是本机 App 的流量）。

## 还没做的（M1 明确不碰）

- **ICMP**：ping 不通，隧道只处理 TCP/UDP
- **代理出站没有实测**：socks5 / http 代理的握手写了，但模拟器上没有代理服务器可打
- **链式代理只走第一跳**：数据面只支持单代理
- **UDP 走代理降级直连**：和 macOS 版对链的处理一致
- **DNS 域名规则**：DNS 走的是系统的解析器，还没接管（M2）
- **按 App 规则的完整化**：归属已知，包名规则可用了，但「按 App 选卡」的界面和逻辑没做完（M3）
- **双卡双出口**：模拟器没有两张卡，只能真机验

## 真机验收步骤

```bash
# 1. 装
adb install -r Android/app/build/outputs/apk/debug/app-debug.apk

# 2. 看网络与卡：记下两张 CELLULAR 的 handle
adb shell am broadcast -n com.sdpong.proxiroute/.probe.ProbeCommandReceiver \
  -a com.sdpong.proxiroute.probe.DUMP

# 3. 每张网各测一次外部 IP，两条必须不同
adb shell am broadcast -n com.sdpong.proxiroute/.probe.ProbeCommandReceiver \
  -a com.sdpong.proxiroute.probe.RUN_EGRESS

# 4. 开网关（appops 先允许 ACTIVATE_VPN）
adb shell appops set com.sdpong.proxiroute ACTIVATE_VPN allow
adb shell am broadcast -n com.sdpong.proxiroute/.probe.ProbeCommandReceiver \
  -a com.sdpong.proxiroute.probe.GATEWAY

# 5. 手机上开 Chrome 走国内站，看连接表里两条流是不是走了不同的卡
# 6. 停网关
adb shell am broadcast -n com.sdpong.proxiroute/.probe.ProbeCommandReceiver \
  -a com.sdpong.proxiroute.probe.GATEWAY_STOP
```

界面上：网关开关 → 选出口卡 → 选规则 → 开。连接表会显示每条流走了哪张卡。

## 复现方式

```bash
# 起模拟器
SDK="$HOME/Library/Android/sdk"
"$SDK/emulator/emulator" -avd probe34 -no-window -no-audio -no-boot-anim -no-snapshot \
  -gpu swiftshader_indirect -port 5554
adb -s emulator-5554 shell getprop sys.boot_completed   # 等 1

# 构建与安装
cd Android
ANDROID_HOME="$HOME/Library/Android/sdk" ./gradlew :app:assembleDebug --console=plain
adb -s emulator-5554 install -r app/build/outputs/apk/debug/app-debug.apk   # 认准 Success

# 免授权 + 开网关
adb -s emulator-5554 shell pm grant com.sdpong.proxiroute android.permission.READ_PHONE_STATE
adb -s emulator-5554 shell appops set com.sdpong.proxiroute ACTIVATE_VPN allow
adb -s emulator-5554 shell am broadcast -n com.sdpong.proxiroute/.probe.ProbeCommandReceiver \
  -a com.sdpong.proxiroute.probe.GATEWAY

# 端到端：真实 HTTP
adb -s emulator-5554 shell "printf 'GET / HTTP/1.0\r\nHost: www.baidu.com\r\nConnection: close\r\n\r\n' \
  | toybox nc -w 12 180.101.51.73 80"

# 看日志
adb -s emulator-5554 logcat -d -s ProxiRouteProbe
```

## 真机上的结论（后补）

模拟器跑通之后，又在**荣耀 MBH-AN10 / Android 17** 上验了一遍，完整结论写在
[`M1-DEVICE-REPORT.md`](M1-DEVICE-REPORT.md)。有一条把本报告的结论改了口径：

> **「按 handle 现取 Network 绑卡出站」这条路，在 Android 14+ 的普通 App 上只对默认数据卡成立。**
> 第二张卡的网是受限网，socket 绑上去直接 EPERM；按订阅要网（`setSubscriptionIds`）
> 机器受理但永远不送网。出口卡因此改成**按订阅号记**，要来的网还要**核对归属**才用，
> 要不到就降级并把这件事说清楚。

## M2 要带走的结论

1. **校验和要拿真报文当标尺**，不能自己验自己 —— 这条已经写进回归测试。
2. **「本地地址测试」会走本地路由绕开隧道**，端到端验收必须用公网地址。
3. **TCP 选项必须回带**，否则带时间戳的客户端握手不成立。
4. 用户态 TCP 栈能扛住真实 Linux 客户端（系统 TCP 栈 + Chrome 的流量都在跑）。
5. 剩下的坑按优先级：**双卡双出口（真机）> 代理出站实测 > DNS 接管（M2）> 按 App 规则（M3）**。
