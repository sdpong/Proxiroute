# ProxiRoute for Android — M0 能力探针

这个目录不是网关本体，是**能力探针**：一个只回答问题、不干活的安卓 App。

安卓版分流网关的全部设计都架在三件事上，这三件事在不同的机器上不一定都成立，
所以先用一个最小的 App 把它们问一遍，问清楚了再动手写网关。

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
adb shell am broadcast -n $R -a $A.RUN_TUNNEL --es target all     # 开隧道抓全部
adb shell am broadcast -n $R -a $A.SELF_TEST --es target 1.1.1.1  # 自测连接
adb shell am broadcast -n $R -a $A.STOP_TUNNEL
adb shell am broadcast -n $R -a $A.EXPORT                         # 写报告文件

adb logcat -d -s ProxiRouteProbe                                 # 探针说的话
```

Release 版没有这个接收器：外面没法让这个 App 做什么事。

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

- **隧道只抓不转**：被抓的连接会超时。这是设计，不是 bug，界面上有红字提示。
- **抓 `all` 会让机器断网**：探针不实现转发。真实网关必须在用户态把流量送出去，
  否则用户会以为手机坏了。
- **必须声明 `QUERY_ALL_PACKAGES`**：否则 `getPackagesForUid()` 对非系统 App
  返回空，「按包名指定 App」会漏掉 Chrome 这类主流 App。实测已验证。
- **隧道重建后有一段 EPERM 窗口**：「抓全部」的隧道关掉后约 10–60 秒内，
  `bindSocket` 绑定蜂窝网络会返回 EPERM，之后自愈。网关不能缓存 `Network` 对象，
  要按 `handle` 现取现用并退避重试。
- **网络身份用 `getNetworkHandle()`**：`getNetworkId()` 在 API 34 的公开 SDK 里
  已不存在，而且 netId 会因网络代理重启而互换，只有 handle 稳定。
- **隐藏 API 随时会变**：`getDataNetwork` 和 `getConnectionOwnerUid` 都是
  `@SystemApi`，Google 没有兼容承诺。探针已经全部走反射并在失败时说明原因，
  但任何一环失效都要有人工标注这条退路。
- **`getSubscriptionIds()` 要 Android 15**：本工程 compileSdk 34，
  走不到那条路，只能反射。
- 探针**只处理 IPv4 和基本 IPv6**，IPv6 扩展头只做了常见几种。

## 文件地图

```
Android/
├── app/src/main/java/com/sdpong/proxiroute/
│   ├── MainActivity.kt              诊断页
│   ├── probe/
│   │   ├── ProbeModel.kt            数据形状
│   │   ├── ProbeRepository.kt       探针状态的唯一存放处
│   │   ├── NetworkInventory.kt      网络清单 + 卡映射（反射 + 人工标注）
│   │   ├── UidResolver.kt           连接归属查询（反射 + 失败分类）
│   │   ├── EgressProbe.kt           绑卡出口探测
│   │   └── CaptureTunnelService.kt  诊断隧道（只抓不转）
│   └── ui/theme/Theme.kt            配色
└── app/src/main/AndroidManifest.xml 权限与前台服务声明
```

## 下一步

M0 结论出来之后，按结论决定 M1：垂直切片（一条 TCP 流从隧道进来、按规则决定
DIRECT 还是 PROXY、绑卡出去、原路送回）。规则引擎、DNS 名表、`.pbprofile`
配置格式从 macOS 版移植 Kotlin，数据面参照 Linux 版的 `pb_relay.c` 重写。
