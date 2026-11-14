# 第二张卡：不用 root 的路子，和它们在这台机器上的下场

日期：2026-11-14
设备：**荣耀 MBH-AN10，Android 17（SDK 37）**
卡：实体卡 1 = 中国电信 460/11（subId 3，slot 0），实体卡 2 = CTExcel 234/33（subId 4，slot 1，漫游）
上一份：`M1-DEVICE-REPORT.md`（真机验收）

## 一句话结论

**这台机器上，第二张卡不能和第一张卡同时承载公网流量。**

不是我们的锅，也不是 root 不够的问题，是这套 ROM 的 telephony 层就不给非默认数据卡建第二条 PDP 上下文。
所以「两张卡同时出站」在**无 root、无 carrier 特权、ROM 不支持并发双卡**这三个条件同时成立时，是做不到的；
能做成的是「一次一张卡，卡是全局开关」。

于是产品形态被平台逼成了这样：

- **轴一（路由）**照样成立：按规则/按程序决定走直连、代理、拦截。
- **轴二（出口）**从「两张卡各走一路」收缩成「**这条流从哪张网出去**」：蜂窝（当前默认卡）/ Wi-Fi / 代理。
- 「按程序指定卡」**代码上已经做完**（见 `M3-REPORT.md`）：程序 A 指定卡 1、程序 B 指定卡 2 这件事，
  数据面完全支持；能不能真同时走两张卡，看机器给不给第二条 PDP 上下文 —— 这台机器不给。

## 这台机器上的事实（都是量出来的，不是抄文档）

### 一、同一时刻只有默认数据卡有公网网

| 时刻 | 卡 1（sub 3） | 卡 2（sub 4） |
|---|---|---|
| 默认卡 = 卡 1 | `INTERNET&NOT_RESTRICTED`，IPv4 `10.53.148.216`，APN `ctnet` | 只有 IMS 信令网：`IMS&MMTEL`，**没有 INTERNET**，**不受限 → 绑 socket = EPERM** |
| 默认卡 = 卡 2 | 数据连接被拆掉（`mDataConnectionState=0`），只剩 IMS | `INTERNET&NOT_RESTRICTED`，IPv4 `10.51.16.100`，APN `everywhere`（漫游） |

切卡之后卡 2 的那条网是完整的：`SUPL&IA&INTERNET&NOT_RESTRICTED&TRUSTED&NOT_VPN&VALIDATED`。
所以「受限」不是卡 2 的固有属性，而是**没被选中的卡只有信令网**。

### 二、切默认数据卡的正确姿势（`settings put` 是假的）

```bash
settings put global multi_sim_data_call 4     # 只改镜像，框架不理它
```

改完 `defaultDataSubId` 纹丝不动（还是 3），蜂窝也不换。
**系统设置界面里改「默认移动数据」才真的切**（写的是订阅数据库）：

```bash
adb shell am start -a android.settings.NETWORK_OPERATOR_SETTINGS   # → SIM 卡管理 → 默认移动数据
```

切完立刻生效：`multi_sim_data_call=4`、`defaultDataSubId=4`、`mActiveDataSubId=4`。

### 三、按订阅要网：框架受理，但永远不送网

`NetworkRequest.Builder.setSubscriptionIds({4})`（隐藏 API，Android 15 起）：

```
卡 4 的网已经要了，等它来          ← 框架受理了（框架日志能看到 SubscriptionIds: {4}）
随便要来的网是卡 3 的，不是卡 4 的，不用了   ← 退路拿回来的是卡 3 的网，被归属校验挡掉
卡2 订阅4 中国电信— CTExcel：这张卡的网还没起来
```

也就是说：**请求被受理 ≠ 会建网**。Honor 的 DataService 只为默认数据订阅建 PDP 上下文。

框架自己把话说得更直白（`ConnectivityService` 的日志）：

```
D/ConnectivityService: requestNetwork for uid/pid:10610/5037 ... SubscriptionIds: {4}
D/ConnectivityService: reject req: uid/pid:10610/5037 ... SubscriptionIds: {4}
```

**`reject req` —— 请求被框架直接拒了，不是「没等到」。**

### 三之二、五种要法，一种都不通

探针 `RUN_SUB_REQUEST --es sub 4`（一次一种姿势，每次都在广播时限内），机器上的答复：

| 姿势 | 结果 |
|---|---|
| 只要蜂窝 | 等不到（连没有 INTERNET 的 IMS 网都不给） |
| 蜂窝+互联网 | 拿到的是**卡 3** 的网（`订阅=3`），绑得上，本地 `10.53.148.216` |
| 蜂窝+互联网+按订阅 `{4}` | 等不到（框架 `reject req`） |
| 蜂窝+互联网+不受限+按订阅 `{4}` | 等不到（同上） |
| 蜂窝+互联网+平台规格 `TelephonyNetworkSpecifier` | 拿到的还是**卡 3** 的网 —— 规格没造出来，隐藏 API 把那个构造器滤掉了（`这个类没有能用订阅号造出来的构造`） |

最后一条值得单独记：`TelephonyNetworkSpecifier` 这个类**在机器上是存在的**
（框架自己的日志里就写着 `Specifier: <TelephonyNetworkSpecifier [mSubId = 3]>`），
但它的 `int` 构造器是隐藏 API，`getDeclaredConstructors()` 里根本看不到 ——
**隐藏 API 名单拦住的不是调用，是「看见」**。所以这条路对我们这种普通 App 是关着的。

### 四、公开 API 面（本地 `android.jar` 逐个核对）

| API | 结论 |
|---|---|
| `SubscriptionManager.getDefaultDataSubscriptionId()` | 公开（API 29+） |
| `SubscriptionManager.setDefaultDataSubscriptionId()` | **没有公开的 setter**（各版本 android.jar 里都查不到） |
| `ConnectivityManager.requestNetwork(req, cb, int)` | 那个 int 是 **timeoutMs**（API 26 起），不是订阅号 |
| `TelephonyNetworkSpecifier` | API 30 起有，但**到 API 36 构造器仍未公开**（可用反射构造） |
| `NetworkRequest.Builder.setSubscriptionIds(Set)` | 隐藏 API，唯一能按订阅要网的路子 |
| `VpnService.Builder.setUnderlyingNetworks()` | 公开；官方说明就是「让 VPN 绑到指定网络（如只走 Wi-Fi 或只走移动数据）」，但**每次网络变化都要重新调**，且受限网放进去会让整批失效 |

### 五、厂商自己给的路子

- **智能切换上网卡**（SIM 卡管理页）：按网络质量和通话状态**临时**切到卡 2 上网。仍是全局切换，不是并发。
- **5G 省电模式 / WLAN 断开时自动使用移动数据**（高级页）：只影响蜂窝 bearer 什么时候在，不影响并发。

## GitHub / 社区上「第二张卡、不用 root」的路子，逐条对账

| 方案 | 出处 | 实际做法 | 能不能让第二张卡出站 |
|---|---|---|---|
| 按订阅要网 + `Network.bindSocket` | 我们 M1 的做法；AOSP 隐藏 API `setSubscriptionIds` | 框架为该订阅建网并交给 App，App 绑 socket | **本机不行**：框架受理但不送网 |
| `TelephonyNetworkSpecifier` | 三星 S26 DSDA 的公开报道：`.setNetworkSpecifier(TelephonyNetworkSpecifier(SIM2_SUB_ID))` 能拿到 SIM2 的 Network | 用平台规格点名订阅，modem 同时维持两个 PDP | 待验（本轮探针已加这一姿势） |
| `bindProcessToNetwork` / `bindSocket` | `ipification/ipification-mobile-sdk-code-snippet`（权限：INTERNET / ACCESS_NETWORK_STATE / **CHANGE_NETWORK_STATE** / ACCESS_WIFI_STATE） | 整个进程绑到某张网 | 只能**整进程**切；目标网必须已经存在且不受限 —— 本机第二张卡的网根本不存在 |
| NetGuard / Data Switch 一类 | 本地 VPN（VpnService + addDisallowedApplication） | 掐掉某 App 的 Wi-Fi，让它落到蜂窝 | 只能把 App 赶到**当前默认卡**，指定不了第二张卡 |
| `cmd netpolicy set metered-network <id> true` / `add restrict-background-blacklist <uid>` | digitash 等文章 | 把 Wi-Fi 标成计量、把 uid 加进白名单 | 系统级开关，粒度是「后台/前台」，不给 App 选卡 |
| `cmd phone` 系列 | 本机 `cmd phone help` | 只有 `has-carrier-privileges` / `ims` / `cc` / `radio` / `data enable|disable` | **没有切数据卡的命令** |
| root / carrier 特权 / 改 modem | — | 直接开第二条 PDP，或拿 `android.telephony.carrierprivileged.*` | 超出本项目范围（我们的红线：无 root） |

顺带记一条公开报道里的坑（对三星 S26 Ultra 的评估）：**把 socket 绑到 SIM2 的 Network 上，可能让 SIM1 的默认 PDP 上下文掉线**。
也就是说即使 ROM 支持并发，绑卡这件事本身也可能反过来伤到第一张卡 —— 真到那一步必须实测。

## 顺带量到的一个副作用

网关要一张卡的网络时，机器会为它建一条数据连接（PDP 上下文）。
**网关放手，那条连接也就散了**：网关一关，`mDataConnectionState` 从 2 回到 0，
手机的蜂窝连接跟着没了 —— 这台机器上 Wi-Fi 连着的时候蜂窝数据本来就不常在。

反过来也成立：**网关开着的时候，那个握着蜂窝网的 App 会让手机的蜂窝连接一直活着**
（每分钟几 KB 的信令流量）。这不算坏事，但要心里有数。

## 结论与对设计的约束

1. **「两卡同时出站」在这台机器上做不到**，原因已量到「框架不为非默认订阅建 PDP 上下文」这一层，不是权限问题。
2. **能做的**：按规则/按程序决定每条流的**走向**和**从哪张网出去**（蜂窝=当前默认卡，或 Wi-Fi）。
   「按程序指定卡」的代码已经写完并跑通（`M3-REPORT.md`），卡号写的是订阅号，机器换卡也不怕。
3. **降级必须说清楚**：指定的卡拿不到时，流量改走机器自己用的那张网，并在界面上写明
   「这台机器不给这张卡用（受限），选了会改走机器自己用的那张网」—— 悄悄换卡是最糟的做法。
4. **要网的姿势要做成可扩展的**：万一换一台支持并发双卡的机器（Samsung DSDA 那类），
   我们只要多一种要网姿势就能用上第二张卡。所以探针里把五种姿势（只要蜂窝 / 蜂窝+互联网 /
   按订阅 / 按订阅+不受限 / 平台规格）做成了一排，同一个命令一次全试完，谁行谁不行一目了然。
5. **切默认数据卡这件事本身可以做成产品动作**：界面里选「这张卡当上网卡」，
   走的是订阅数据库那条路（系统设置界面的做法），不是 `settings put` 那种假动作。
