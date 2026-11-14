# ProxiRoute 安卓版 M1 真机验收报告

日期：2026-11-14
设备：**荣耀 MBH-AN10，Android 17（SDK 37）**
卡：两张，都是中国电信 —— subId 3 = 国内卡（460/11，NR），subId 4 = 英国 CTExcel 漫游卡（234/33）
上一份：M1 结论报告（模拟器，见 `M1-REPORT.md`）

## 一句话结论

**网关在真机上是通的，而且能让流量从指定的那张卡出去。**
微信、Facebook、Twitter 的流量被隧道接管、问出归属、按规则决策，然后**从卡 3 的蜂窝网出去**
（源地址 `10.52.83.100`，不是 Wi-Fi 的 `192.168.254.247`），握手答完，响应原路送回。

同时查清了一件必须写进设计的事：**第二张卡在 Android 14+ 上普通 App 用不了** ——
它的网是「受限网」，socket 绑上去直接 EPERM。这不是我们的 bug，是安卓的新规矩。

## 这台机器上的四张网

| 网 | 接口 | 卡 | 可用 |
|---|---|---|---|
| rmnet_data1 | 10.52.83.100（NR） | 卡 3 | **是** |
| rmnet_data2 | 2a00:23ee:…（漫游 IPv6） | 卡 4 | 否（受限） |
| rmnet_data5 | 240e:573:… | 卡 3 | 否（受限，IMS 信令网） |
| wlan0 | 192.168.254.247 | — | 是 |

「可用」= 机器肯让这个 App 绑 socket（`NET_CAPABILITY_NOT_RESTRICTED`）。

## 逐条验收

| # | 要验的 | 结果 | 证据 |
|---|---|---|---|
| 1 | 网关整体跑得通 | ✓ | 微信/Facebook/Twitter 的流进隧道、握手答完 |
| 2 | 归属识别 | ✓ | `uid=10536 包=com.tencent.mm`、`com.facebook.katana`、`com.twitter.android` |
| 3 | 卡↔网络映射 | ✓ | `NetworkCapabilities.getSubscriptionIds()` 直接给出 subId |
| 4 | 隐藏 API `getDataNetwork()` | ✗ | Android 17 上被隐藏 API 挡住，返回空 |
| 5 | **指定卡出站（默认数据卡）** | ✓ | 源地址 `10.52.83.100`（蜂窝），不是 Wi-Fi |
| 6 | 指定卡出站（第二张卡） | ✗ | 那张网受限，绑 socket = EPERM |
| 7 | 按订阅要网 | ✗ | 请求被受理（框架日志 `SubscriptionIds: {3}`）但永远不送网 |
| 8 | 要不到时的降级 | ✓ | 改走机器自己用的那张网，并把这件事说清楚 |

关键日志（第 5 条）：

```
出口：直连，走卡 3
出口绑好了：卡 3（1407860002829）
出口要连 180.101.242.227:80
出口连上了 180.101.242.227:80 本地=10.52.83.100
握手答了：180.101.242.227:80
```

## 挖出来的四件事

### 一、受限网：第二张卡不是我们的

Android 14+ 有「受限网」：没有 `NET_CAPABILITY_NOT_RESTRICTED` 的网，socket 绑上去会被内核拒：

```
出口 网络1339140526093 CELLULAR：失败 SocketException:
  Binding socket to network 311 failed: EPERM (Operation not permitted)
```

AOSP 的 CTS 里写着这条规矩：受限网只有持有 `CONNECTIVITY_USE_RESTRICTED_NETWORKS`
（签名级权限）或被列入 `uids_allowed_on_restricted_networks` 的 App 才能绑。
普通 App 两个都没有。

在这台机器上，受限的是 **IMS 信令网**和 **第二张卡的数据网**；
不受限的是 **默认数据卡（卡 3）的数据网**。

> 这条不是「这台机器的毛病」，是安卓的新规矩：**默认数据卡随便用，第二张卡是别人的东西**。
> M0 的结论「双卡双出口成立」要按这个改口：在 Android 14+ 的普通 App 上，
> 双卡同时出站**做不到**；能做到的是「指定默认数据卡出站」。

### 二、隐藏 API 死了，公开 API 活了

M0 用 `TelephonyManager.getDataNetwork()`（隐藏方法）反查卡↔网，在 Android 17 上返回空。

活路是 `NetworkCapabilities.getSubscriptionIds()`（**API 35 起是公开 API**），
用反射调用就行，不用任何权限：

```
网络1296190853133 传输=CELLULAR 接口=rmnet_data0 卡=3 (平台说的) 平台说的卡=3 可用=是
网络1339140526093 传输=CELLULAR 接口=rmnet_data4 卡=4 (平台说的) 平台说的卡=4 可用=否（受限）
```

### 三、要蜂窝网，请求里必须有 INTERNET

拿矩阵实验试出来的：

| 请求 | 结果 |
|---|---|
| 只要蜂窝 | **没有等到** |
| 蜂窝 + INTERNET | **拿到了**（handle 1352025427981） |
| 蜂窝 + INTERNET + 订阅号 | 没有等到 |

`NetworkRequest.Builder()` 默认**不带** `NET_CAPABILITY_INTERNET`，
而不带它的蜂窝请求，机器不会送网给你。

### 四、按订阅要网需要 CHANGE_NETWORK_STATE

第一次请求被机器直接顶回来，原因说得很清楚：

```
卡 4 要网失败：com.sdpong.proxiroute was not granted either of these permissions:
android.permission.CHANGE_NETWORK_STATE, android.permission.WRITE_SETTINGS.
```

`CHANGE_NETWORK_STATE` 是 **normal 级权限**，manifest 里声明就行，不用问用户。
声明之后请求被受理了（框架日志里能看到 `SubscriptionIds: {3}`），
但网还是不来 —— 这台的机器不给没有 carrier 特权的 App 按订阅的网
（`cmd phone has-carrier-privileges com.sdpong.proxiroute` → `false`）。

**能用的路子**是：不要一张随便的蜂窝网，但要**任何**蜂窝网，然后**核对它属于哪张卡**：

```
卡 3 的网来了（随便要的，是卡 3 的）
```

不对就退回去 —— 宁可没有这张卡，也不把流量送到错的卡上。

## 改了什么

M1 模拟器版是「按网络 handle 记出口卡」，真机上这条路走不通（网络是换的，受限的还绑不上）。
现在改成**按订阅号（卡）记**，并且：

- 新增 `core/CardNetworks.kt`：按订阅要网；要不到就随便要一张蜂窝网，**核对归属**再用；
- 新增权限 `CHANGE_NETWORK_STATE`（normal 级）；
- `setUnderlyingNetworks()` 只报**能用**的网（把受限的 IMS 网塞进去会让整批失效）；
- 兜底选网不再挑受限网；
- 要不到要的那张卡时，**改走机器自己用的那张网，并在日志和界面上说清楚**，
  不悄悄换卡；
- 界面上每张卡标出「这台机器给不给用」。

## 还没做到的

- **双卡同时出站**：这台机器上普通 App 做不到（见上）。真要做得靠 carrier 特权，
  或者让用户把默认数据卡切过去（那就不是「两条流走两张卡」了）。
- **代理走另一张卡**：代理本身还没在真机上验过（没有可用的代理服务器）——
  数据面那半截已经和直连走同一条路，差的只是出口那张网。
- **卡 4 的 IPv6-only**：漫游卡拿到的网只有 IPv6 地址，隧道对 IPv6 的支持还没测过。
- **归属命中率的统计**：真机上归属全对，但没做「抓全部流量」的批量统计（M0 的 92% 是模拟器上的数）。

## 复现方式

```bash
D=<你的设备>
R=com.sdpong.proxiroute/.probe.ProbeCommandReceiver
A=com.sdpong.proxiroute.probe

adb -s $D install -r Android/app/build/outputs/apk/debug/app-debug.apk
adb -s $D shell pm grant com.sdpong.proxiroute android.permission.READ_PHONE_STATE
adb -s $D shell appops set com.sdpong.proxiroute ACTIVATE_VPN allow

# 看网络和卡（哪张卡可用、机器说它属于哪张卡）
adb -s $D shell am broadcast --include-stopped-packages -n $R -a $A.DUMP

# 让直连走卡 3，再开网关
adb -s $D shell am broadcast --include-stopped-packages -n $R -a $A.SET_CARD --es card 3
adb -s $D shell am broadcast --include-stopped-packages -n $R -a $A.GATEWAY

# 手机上随便用几个 App，看日志里出口绑的是哪张网、本地地址是哪个
adb -s $D logcat -v brief | grep ProxiRouteProbe
```

> 这台机器的 logcat 缓冲区轮转很快，**要实时抓**（`logcat` 一直开着），
> 事后再 `logcat -d` 多半已经读不到了。

## 给 M2 的结论

1. **出口卡按订阅号记，不按网络 handle**：网络会换，会受限，卡不会。
2. **受限网要认出来**：`NET_CAPABILITY_NOT_RESTRICTED` 是那张网能不能用的判据，
   不要等到 bind 报错才知道。
3. **要来的网要核对归属**：随便要一张蜂窝网时，它可能是另一张卡的。
4. **要不到就降级，但要说**：悄悄换卡是最糟的做法。
5. **权限是 normal 级的就自己声明**：`CHANGE_NETWORK_STATE` 不用问用户。
