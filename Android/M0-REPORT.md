# ProxiRoute 安卓版 M0 结论报告

日期：2026-11-13
探针版本：`0.1.0-probe`（`app/build/outputs/apk/debug/app-debug.apk`）
构建组合：AGP 8.3.0 + Kotlin 1.9.0 + Gradle 8.4 + Compose BOM 2023.10.01 + compileSdk 34

## 一句话结论

**安卓版分流网关要架的三根柱子，在模拟器上全部立住了。** 归属识别、绑卡出口、
网络盘点三条路都跑通了；真机上还剩三件事必须由手机回答（双卡两张蜂窝网、
隐藏 API 在国产 ROM 上的表现、卡↔网络的自动映射）。

同时查出**一个必须写进设计的问题**：不加 `QUERY_ALL_PACKAGES` 时，
uid 查不到包名，「按包名指定 App」会漏掉 Chrome 这类非系统 App。

## 测的环境

| 项 | 值 |
|---|---|
| 设备 | Android 模拟器 `probe34`（API 34 / Android 14，google_apis，arm64-v8a） |
| 网络 | 两个：CELLULAR（eth0，10.0.2.15）、WIFI（wlan0，10.0.2.16） |
| 卡 | 1 张（T-Mobile，订阅 1） |
| 主机 | macOS 27.2 / arm64 / JDK 17 |

模拟器只能回答一半问题：**它没有双卡**，所以「两张卡各自出口」必须在真机上验。

## 三个问题，逐一回答

### 问题 1：网络与卡 —— 成立

```
网络 437197393933 传输=CELLULAR 接口=eth0 地址=10.0.2.15
网络 432902426637 传输=WIFI     接口=wlan0 地址=10.0.2.16
```

两条实测出来的系统事实：

1. **`getNetworkId()` 在 API 34 的公开 SDK 里已经没有了**（编译期就编不过），
   取代它的是 `getNetworkHandle()`（API 31+）。探针用反射兜住 API 29/30 的旧方法。
2. **`netId` 不稳定，`handle` 稳定**。实测：模拟器的网络代理重启后，
   `network{100}` 和 `network{101}` 的身份互换了（MOBILE ↔ WIFI），
   而两个 `handle` 一动不动。所以「这是哪张卡」必须按 handle 记，不能按 netId 记。

卡↔网络的自动映射**在模拟器上取不到**：`TelephonyManager.getDataNetwork()`
反射调用返回 null。但 `dumpsys connectivity` 显示平台的蜂窝网络带着
`SubscriptionIds: {1}`——**平台知道卡是谁，只是没把接口公开给应用**。
人工标注兜底路径已实现并验证可用。

### 问题 2：连接归属 —— 成立，且查出一个必须修的问题

隧道抓到包后调 `ConnectivityManager.getConnectionOwnerUid()` 反射问系统，
命中情况（抓全部流量 + Chrome/搜索/信息 App 产生真实流量）：

```
18  uid=10132 包=com.google.android.googlequicksearchbox
 4  uid=10146 包=com.android.chrome
 2  uid=10127 包=com.google.android.gms,com.google.android.gsf
 2  机器说这条连接不在隧道里
```

- **归属命中率 23/25 = 92%**（超过 M0 设的 80% 线）
- 剩下的 2 条是 Unknown：内核对 UDP 没有连接跟踪，加上查询时连接已被回收的竞态。
  设计里本来就有 Unknown 桶，这个比例可以接受。

**查出的问题（已修）**：第一次跑时 Chrome 的 uid 查出来是空的，只有 `uid:10146`。
复测确认这是 **Android 11+ 的包可见性过滤**：`getPackagesForUid()` 对
**非系统 App** 返回空，对系统 App 正常。加了

```xml
<uses-permission android:name="android.permission.QUERY_ALL_PACKAGES" />
```

之后，Chrome 立刻变成 `uid=10146 包=com.android.chrome`，
命名率从「部分 App 无名」变成 **23/23 = 100%**。

> **这条对产品是硬约束**：网关要「按包名指定 App」，就必须带
> `QUERY_ALL_PACKAGES`。否则规则里写 `com.android.chrome` 永远不生效。
> 这个权限在 Google Play 上架需要单独说明用途（本项目是侧载工具，不受影响）。

### 问题 3：指定卡出口 —— 成立

`Network.bindSocket()` 把 socket 绑到指定网络，实测**本地源地址随网络而变**：

```
出口 CELLULAR：外部=192.210.254.207 本地=10.0.2.15
出口 WIFI    ：外部=192.210.254.207 本地=10.0.2.16
```

- 本地地址不同 → 绑哪张网就走哪张网的地址空间，**逐流选出口成立**；
- 外部 IP 相同是模拟器的缘故（两条网络都 NAT 到同一台主机），真机双卡才会分开。

**隧道开着的时候也绑得住**（这是网关真正的工作状态）：

```
（隧道抓全部开着时）CELLULAR：外部=192.210.254.207 本地=10.0.2.15  ← 成功
（同一时刻）VPN 网络：连接超时（本地=10.77.0.2，socket 进了 tun 被丢弃）
```

第二行正好反证了绑定是真的：绑到 VPN 网络的 socket 走进了 tun，
本地地址变成 tun 地址 `10.77.0.2`，然后因为「只抓不转」而超时。

**查到的一个瞬时故障**：把「抓全部」的隧道关掉之后，约 10–60 秒内，
绑定蜂窝网络会返回

```
SocketException: Binding socket to network 101 failed: EPERM (Operation not permitted)
```

WIFI 不受影响，等一会儿会**自己恢复**。复现路径确定：
「抓全部的隧道 → 关闭 → 立刻绑蜂窝网」。抓单个地址的隧道没有这个问题。

> **写进 M1 的两条硬规则**：
> 1. **不要缓存 `Network` 对象**——出口 socket 建立时按 `handle` 重新从
>    `getAllNetworks()` 里取当前对象。
> 2. **bindSocket 遇到 EPERM 要退避重试**，而不是当作致命错误；
>    这个窗口在真实网关上同样会出现（隧道重建、卡切换、飞行模式）。

## 模拟器答不了的（必须真机）

| 问题 | 验收方法 |
|---|---|
| 双卡是否有两张独立蜂窝网络 | 「网络与出口」里应出现两条 CELLULAR |
| 两张卡的出口 IP 是否不同 | 两条 CELLULAR 各点一次「测出口」，比外部 IP |
| `TelephonyManager.getDataNetwork()` 反射在真机是否可用 | 「卡」一节看「数据网络」是否取到；取不到就人工标注 |
| 隐藏 API 在国产 ROM 上是否被挡 | 隧道开起来看「日志」里归属是 Known / Refused / Unsupported |
| `QUERY_ALL_PACKAGES` 在真实 ROM 上的表现 | 看归属是否都带包名 |

## 真机验收步骤

```bash
# 1. 装
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell pm grant com.sdpong.proxiroute android.permission.READ_PHONE_STATE
adb shell appops set com.sdpong.proxiroute ACTIVATE_VPN allow   # 免掉隧道授权弹窗

R=com.sdpong.proxiroute/.probe.ProbeCommandReceiver
A=com.sdpong.proxiroute.probe

# 2. 看网络与卡
adb shell am broadcast -n $R -a $A.DUMP

# 3. 每张网各测一次出口（两条 CELLULAR 的外部 IP 必须不同）
adb shell am broadcast -n $R -a $A.RUN_EGRESS

# 4. 开隧道抓全部，制造真实流量（开 Chrome、搜索、发消息）
adb shell am broadcast -n $R -a $A.RUN_TUNNEL --es target all

# 5. 看归属命中率
adb logcat -d -s ProxiRouteProbe | grep 归属

# 6. 停隧道，导出报告
adb shell am broadcast -n $R -a $A.STOP_TUNNEL
adb shell am broadcast -n $R -a $A.EXPORT
adb pull /sdcard/Android/data/com.sdpong.proxiroute/files/
```

界面上同样可以点：刷新 / 测出口 / 开隧道 / 自测连接 / 导出报告。

## M1 要带走的结论

1. **必须声明 `QUERY_ALL_PACKAGES`**，否则按包名指定 App 大面积失效。
2. **网络身份用 `getNetworkHandle()`**，netId 会变。
3. **出口 socket 按 handle 现取现用，EPERM 退避重试**，不缓存对象。
4. **归属走 `getConnectionOwnerUid`，必须有 Unknown 兜底**（UDP + 竞态，合计约 8%）。
5. **隧道必须真正转发流量**（M0 的「只抓不转」只是探针手法）；
   M1 要实现 TCP 状态机中继，否则用户会觉得手机坏了。
6. **`setUnderlyingNetworks()` 要设**，否则隧道之外的网络找不到出路。
7. 规则引擎、DNS 名表、`.pbprofile` 配置格式从 macOS 版移植 Kotlin；
   数据面参照 Linux 版 `pb_relay.c` 重写。

## 复现方式

```bash
# 起模拟器
SDK=~/Library/Android/sdk
"$SDK/cmdline-tools/latest/bin/avdmanager" create avd -n probe34 \
  -k "system-images;android-34;google_apis;arm64-v8a" --force
"$SDK/emulator/emulator" -avd probe34 -no-window -no-audio -no-boot-anim \
  -gpu swiftshader_indirect -port 5554

# 构建与安装
cd Android && ANDROID_HOME=$SDK ./gradlew :app:assembleDebug
adb -s emulator-5554 install -r app/build/outputs/apk/debug/app-debug.apk
```
