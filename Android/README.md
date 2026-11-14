# ProxiRoute for Android

这个目录里现在有两样东西：

- **M0 能力探针**（`probe/`）：一个只回答问题、不干活的安卓 App，问清楚这台机器能不能
  架起分流网关。结论见 [`M0-REPORT.md`](M0-REPORT.md)。
- **M1 网关数据面**（`core/` `packet/` `engine/` `ui/GatewaySection.kt`）：接管本机流量，
  按规则决策，由指定卡出站，原路送回。结论见 [`M1-REPORT.md`](M1-REPORT.md)。

探针部分先讲，因为它决定了网关能不能架。

## 要问的三件事

| # | 问题 | 探针里的位置 | 成立则意味着 |
|---|---|---|---|
| 1 | 这台机器有哪些网络？哪张卡对应哪一个？ | 「卡」「网络与出口」两节 | 双卡双出口的「出口」有两个可选对象 |
| 2 | 一条连接出去时，系统能不能说出是哪个 App 开的？ | 诊断隧道 + 「看到的连接」 | 「指定 app 走指定流量」可以实现 |
| 3 | 能不能让一个 socket 单独从某一张卡出去？ | 每条网络上的「测出口」 | 两条流走两张卡可以实现 |

三件事都不成立也没关系：**探针会明确告诉你哪一条不成立**，以及不成立的原因是
「系统不支持」还是「这台机器的实现挡住了」。这是它存在的全部意义。

## 三件事各自是怎么问的

### 问题 1：网络与卡

网络列表是公开接口，`ConnectivityManager.getAllNetworks()` 直接拿。

卡的对应关系没有公开接口：`NetworkCapabilities.getSubscriptionIds()` 要 Android 15
并且只对持 `NETWORK_FACTORY` 的应用填字段；`NetworkRequest.Builder.addSubscriptionId()`
根本不是公开 API。所以探针反射调用 `TelephonyManager.getDataNetwork()`（隐藏方法）
去反查「这张卡的数据网络是哪个 Network」。

反查失败（隐藏 API 限制）时，界面上每条网络旁边有「→卡1 / →卡2 / 清除」按钮，
人可以手工标注，标注结果存在 SharedPreferences 里。

### 问题 2：连接归属

诊断隧道是一个 `VpnService`：系统把机器的流量交给它，它看一眼就丢掉。

丢掉是有意的。探针要回答的是「这条连接是谁开的」，不是「怎么把流量送出去」。
要真送出去就得实现完整的 TCP 状态机 + 回程包 + DNS，那是 M1 数据面的活。

丢包之后，探针用 `ConnectivityManager.getConnectionOwnerUid(protocol, local, remote)`
问系统这条连接属于谁。这个方法是 `@SystemApi`，有三个坑：

- 只有**当前活跃的 VpnService 应用**能问，别人问会得到 SecurityException
  （探针把这种情况单独归为 `Refused`，不当成失败）；
- 部分 ROM 会把它从隐藏 API 黑名单里挡掉 → `Unsupported`；
- UDP 在内核里没有连接跟踪，基本认不出来 → `Unknown`。

所以「归属命中率」这个数字必须**在你的目标机型上实测**，不能照抄文档预期。
验收线是 ≥ 80%（TCP 连接）。

### 问题 3：指定卡出口

`Network.bindSocket(Socket)` 把一个**未连接**的 socket 绑到指定 Network 上，
之后它就只走那张卡。官方文档里 `VpnService.setUnderlyingNetworks()` 明确说
这正是它存在的场景。

探针对每条网络做一次：绑 socket → 连外部回显服务（api.ipify.org 等）→ 读回
「外部看到的来源 IP」+「内核给的本地 IP」。

两张卡的本地地址不同、出口 IP 不同，就说明第 3 条成立。

## 怎么跑

### 构建

```bash
cd Android
./gradlew :app:assembleDebug
# 产物：app/build/outputs/apk/debug/app-debug.apk
```

需要 JDK 17 和 Android SDK（compileSdk 34）。本机已验证的组合：
AGP 8.3.0 + Kotlin 1.9.0 + Gradle 8.4 + Compose BOM 2023.10.01。

### 装到手机上

```bash
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n com.sdpong.proxiroute/.MainActivity
```

没有 USB 调试也能装：把 apk 传到手机上点开安装（需要允许「安装未知应用」）。

### 界面怎么用

1. 进 App → 点「刷新」→ 看「网络与出口」里有没有两条 CELLULAR 网络。
2. 每条网络点「测出口」→ 看「出口」那一行：
   - 两条网络的**本地地址**不同 → 双卡两张网成立；
   - 两条网络的**外部出口 IP** 不同 → 真的分出了两个出口，成立。
3. 隧道一节：
   - 目标填 `1.1.1.1` → 「开隧道」→ 系统弹授权框 → 同意。
     此时只有到 1.1.1.1 的连接被抓住，机器照常能用。
   - 目标填 `all` → 抓全部流量，**期间机器断网**，用来测归属命中率。
   - 「自测连接」会自己发一条到目标的连接，应该在「看到的连接」里出现一条，
     归属是本 App（uid 属于 `com.sdpong.proxiroute`）→ 说明隧道和归属查询都通了。
4. 「导出报告」会写一份 txt 到
   `/sdcard/Android/data/com.sdpong.proxiroute/files/probe-report-*.txt`，
   直接 `adb pull` 出来看。

### 在电脑上跑（调试版才有）

Debug 版带一个广播接收器，可以把整套验收变成几条命令，不用手点屏幕：

```bash
R=com.sdpong.proxiroute/.probe.ProbeCommandReceiver
A=com.sdpong.proxiroute.probe

adb shell appops set com.sdpong.proxiroute ACTIVATE_VPN allow   # 免掉隧道授权弹窗
adb shell pm grant com.sdpong.proxiroute android.permission.READ_PHONE_STATE

adb shell am broadcast -n $R -a $A.DUMP                          # 网络与卡
adb shell am broadcast -n $R -a $A.RUN_EGRESS                     # 每张网测一次出口
adb shell am broadcast -n $R -a $A.RUN_CARD_EGRESS                # 按卡要网，测每张卡的出口
adb shell am broadcast -n $R -a $A.RUN_SUB_REQUEST --es sub 4 --es shape 2   # 试要某张卡的网（姿势 0-4）
adb shell am broadcast -n $R -a $A.RUN_TUNNEL --es target all     # 开隧道抓全部
adb shell am broadcast -n $R -a $A.SELF_TEST --es target 1.1.1.1  # 自测连接
adb shell am broadcast -n $R -a $A.STOP_TUNNEL
adb shell am broadcast -n $R -a $A.EXPORT                         # 写报告文件

# 网关：指定卡、指定程序的卡
adb shell am broadcast -n $R -a $A.GATEWAY                        # 开网关
adb shell am broadcast -n $R -a $A.GATEWAY_STOP                   # 关网关
adb shell am broadcast -n $R -a $A.SET_CARD --es card 3           # 直连走卡 3
adb shell am broadcast -n $R -a $A.SET_APP_CARD --es pkg com.tencent.mm --es card 3  # 微信走卡 3

adb logcat -d -s ProxiRouteProbe                                 # 探针说的话
```

两条真机上踩出来的规矩：

- **广播要带 `--include-stopped-packages`**：App 被强停（比如刚装过）的时候，
  不带这个参数的广播进不去。
- **刚 `install -r` 之后先开一次界面**（`am start`）：装完的 App 是强停状态，
  广播要等它被叫醒才收得到。
- **一次广播别做太久**：超过 60 秒，系统会以「广播 ANR」把 App 杀掉，
  答案也就没了。所以 `RUN_SUB_REQUEST` 一次只试一种姿势（`--es shape 0..4`）。

Release 版没有这个接收器：外面没法让这个 App 做什么事。

## 网关（M1）

### 它是什么

手机**自己的**分流网关：`VpnService` 全量接管本机流量，隧道里逐流读包、问归属、
读规则、决定往哪走，然后用 `Network.bindSocket()` 把出站 socket 绑到指定的那张卡上，
回包在用户态重写序号后原路送回。

安卓没有 root，也没有透明代理的替代方案，所以隧道**必须自己应答握手、自己算序号、
自己收 FIN/RST** —— M1 的数据面就是一套用户态 TCP 栈，参照 Linux 版 `pb_relay.c` 写的。

### 界面怎么用

1. App 里的「网关」一节：开/关网关、选出口卡、选直连还是 Global、编辑规则。
2. 「网关的连接」一节实时显示每条流走了哪张卡、归属是哪个 App。
3. 「网关的日志」一节是网关自己说的话（出口绑到哪张网、握手答了没有、出不去为什么）。

### 规则怎么写

`动作|主机|端口|包名`，留空 = 全匹配：

```
direct|||
proxy|www.youtube.com||com.android.chrome
proxy|api.github.com|443|
```

动作：`direct`（直连）、`proxy`（走代理，代理 id 固定 `p1`）、`chain`（链式，只走第一跳）、
`block`（拦截）。

### 按程序指定卡

规则说的是「走哪条路」，**按程序指定卡说的是「从哪张卡出去」**：
一行一条 `包名=订阅号`，包名后面可以加星号（`com.example.*` 是它底下的整棵树）。

```
com.tencent.mm=3
com.facebook.*=4
```

程序被指了卡，它的流量就从那张卡出去，**走直连还是走代理都一样** ——
半路从另一张卡出去，是没人要求过的事。
拿不到那张卡的时候，流量改走机器自己用的那张网，并且把这件事写在界面和日志里。

卡号写的是**订阅号**（`subId`），不是网卡名：网络会换、会受限、会重建，卡不会。

### 规则引擎和 macOS 版是同一份

`engine/` 是 macOS 版 `ProxyRuleEngine.swift` 的 Kotlin 移植。
两版只允许有一处语义差别：macOS 跳过带程序的规则（网关流量来自别的机器），
安卓相反（隧道里的流量本来就是本机 App 的流量），所以安卓用 `packages` / `uids` 表达。

这个差别之外的每一条规则，两个平台必须一模一样。做法是拿 Swift 原版跑出 173 行输出，
固化成 `app/src/test/resources/engine-swift-reference.txt`，Kotlin 版逐行比对（`EngineParityTest`）。

### 跑一下

```bash
R=com.sdpong.proxiroute/.probe.ProbeCommandReceiver
A=com.sdpong.proxiroute.probe

adb shell appops set com.sdpong.proxiroute ACTIVATE_VPN allow
adb shell am broadcast -n $R -a $A.GATEWAY        # 开网关
adb shell am broadcast -n $R -a $A.GATEWAY_STOP   # 关网关

# 端到端：真实 HTTP 请求走隧道
adb shell "printf 'GET / HTTP/1.0\r\nHost: www.baidu.com\r\nConnection: close\r\n\r\n' \
  | toybox nc -w 12 180.101.51.73 80"

adb logcat -d -s ProxiRouteProbe
```

已知边界：ICMP 不处理（`ping` 不通）；UDP 走代理降级为直连；链式代理只走第一跳；
双卡双出口必须在真机上验（模拟器只有一张卡）。

## 验收标准

真机上跑完，满足下面三条，M0 就算通过：

1. **两张卡的网络都能列出来**，并且能对应到卡（自动反查或人工标注都行）。
2. **归属命中率 ≥ 80%**（只统计 TCP；UDP 不计入分母）。
3. **两张卡各自的出口 IP 不相同**，或至少本地地址不同且能证明绑定生效。

任何一条不成立，M0 的结论就是「这条路在目标机型上不通」，要改设计而不是硬上。

模拟器（API 34）上已经跑过的结果写在 [`M0-REPORT.md`](M0-REPORT.md)：
归属命中率 92%、命名率 100%、绑卡出口成立；同时查出
**必须声明 `QUERY_ALL_PACKAGES`**（否则非系统 App 的包名查不出来）
和**隧道重建后有一段 EPERM 窗口**这两件必须写进 M1 设计的事。

## 风险与边界

- **探针的隧道只抓不转**：被抓的连接会超时。这是探针的设计，不是 bug，界面上有红字提示。
  真正的网关（M1）会自己应答握手并把流量送出去。
- **抓 `all` 会让机器断网**：探针不实现转发。真实网关必须在用户态把流量送出去，
  否则用户会以为手机坏了。
- **必须声明 `QUERY_ALL_PACKAGES`**：否则 `getPackagesForUid()` 对非系统 App
  返回空，「按包名指定 App」会漏掉 Chrome 这类主流 App。实测已验证。
- **隧道重建后有一段 EPERM 窗口**：「抓全部」的隧道关掉后约 10–60 秒内，
  `bindSocket` 绑定蜂窝网络会返回 EPERM，之后自愈。网关不能缓存 `Network` 对象，
  要现取现用并退避重试。
- **网络身份用 `getNetworkHandle()`**：`getNetworkId()` 在 API 34 的公开 SDK 里
  已不存在，而且 netId 会因网络代理重启而互换，只有 handle 稳定。
- **隐藏 API 随时会变**：`getDataNetwork` 和 `getConnectionOwnerUid` 都是
  `@SystemApi`，Google 没有兼容承诺。探针已经全部走反射并在失败时说明原因，
  但任何一环失效都要有人工标注这条退路。
  真机上已经证实：`getDataNetwork` 在 Android 17 上被挡死，
  `getConnectionOwnerUid` 还能用（荣耀 Android 17 上微信、Facebook、Twitter 都认得出来）。
- **`getSubscriptionIds()` 要 Android 15**：本工程 compileSdk 34，
  走不到那条路，只能反射 —— 但真机上它**不需要任何权限**就把卡说了出来，
  是卡↔网映射的正路。
- **第二张卡的网在 Android 14+ 是「受限网」**：普通 App 绑上去直接 EPERM，
  按订阅要网也不给（没有 carrier 特权）。**默认数据卡的网才能用。**
  这条把「双卡同时出站」这个目标改了口径，详见
  [`M1-DEVICE-REPORT.md`](M1-DEVICE-REPORT.md)。
- **要蜂窝网，请求里必须有 `NET_CAPABILITY_INTERNET`**：
  `NetworkRequest.Builder()` 默认不带，不带就永远等不到蜂窝网。
- **按订阅要网要 `CHANGE_NETWORK_STATE`**：normal 级权限，manifest 声明即可。
- 探针**只处理 IPv4 和基本 IPv6**，IPv6 扩展头只做了常见几种。

## 文件地图

```
Android/
├── app/src/main/java/com/sdpong/proxiroute/
│   ├── MainActivity.kt              诊断页 + 网关页
│   ├── packet/                      包层（纯 Kotlin）
│   │   ├── IpPacket.kt              IP 包解析
│   │   ├── PacketBuilder.kt         IP/TCP/UDP 构造
│   │   ├── InternetChecksum.kt      校验和
│   │   └── TcpOptions.kt            TCP 选项的解析与回带
│   ├── core/                        数据面
│   │   ├── GatewayTunnelService.kt  网关本体（VpnService）
│   │   ├── TcpFlow.kt               一条 TCP 流的完整状态机
│   │   ├── UdpFlow.kt               一条 UDP 流
│   │   ├── FlowTable.kt             流表与规则决策的接线
│   │   ├── EgressOpener.kt          绑卡出站、代理握手、EPERM 退避
│   │   ├── Exit.kt / GatewaySettings.kt / TunnelWriter.kt / RuleText.kt
│   ├── engine/                      规则引擎（macOS 版的 Kotlin 移植）
│   ├── probe/                       M0 探针
│   │   ├── ProbeModel.kt            数据形状
│   │   ├── ProbeRepository.kt       探针状态的唯一存放处
│   │   ├── NetworkInventory.kt      网络清单 + 卡映射（反射 + 人工标注）
│   │   ├── UidResolver.kt           连接归属查询（反射 + 失败分类）
│   │   ├── EgressProbe.kt           绑卡出口探测
│   │   └── CaptureTunnelService.kt  诊断隧道（只抓不转）
│   ├── ui/
│   │   ├── GatewaySection.kt        网关的界面
│   │   └── theme/Theme.kt           配色
│   └── AndroidManifest.xml          权限与前台服务声明
├── app/src/test/                    JVM 单测（39 个）
├── M0-REPORT.md                     M0 结论
└── M1-REPORT.md                     M1 结论
```

## 下一步

M1 已在模拟器上端到端跑通（公网 HTTP + DNS），结论写在 [`M1-REPORT.md`](M1-REPORT.md)；
真机（荣耀 Android 17）上也跑通了，结论写在 [`M1-DEVICE-REPORT.md`](M1-DEVICE-REPORT.md)。
接下来按这个顺序走：

1. **真机验收已做**：网关、归属、指定卡出站都通了；第二张卡被安卓的「受限网」规矩挡住，
   原因和退路写在 [`M1-DEVICE-REPORT.md`](M1-DEVICE-REPORT.md)。
2. **M2**：接管 DNS，把域名规则接上（现在域名规则只能匹配 IP）。
3. **M3**：按 App 规则的完整化 —— 「按 App 选卡」的界面与逻辑。
4. **M4**：完整 UI 与配置格式（`.pbprofile`）。
