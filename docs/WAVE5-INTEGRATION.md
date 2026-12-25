# Wave 5 集成记录：WP15 Android 并入主线 / WP16 发布与回归

> 日期：2026-12-25  
> 集成工作树：`/Volumes/mydata/Downloads/ProxyBridge-wp00`（分支 `feature/round159-wp00-contracts`，在 WP00–WP14 基础上合入 WP15/WP16 未提交改动）  
> 主仓库 `ProxyBridge-src` 未改动（HEAD `187fbaf`，分支 `feature/macos-dnsresolver-hermetic`，工作区干净）。未 commit / 未 push。

## 一、WP15：Android 并入主线

Android 目录原有 M0/M1/M3 基础：`GatewayTunnelService`（`VpnService` 数据面与 user-space TCP/UDP）、`UidResolver`/`FlowOwner`（`ConnectivityManager.getConnectionOwnerUid` 归属反查与包名）、双卡出口与 `ProxyRuleEngine`（与 macOS 规则语义对齐）。本轮补齐 WP15 要求的其余能力并接入 `Android/` 主线目录：

- 新增 `Android/app/src/main/java/com/sdpong/proxiroute/engine/DnsPolicy.kt`：
  - 与 macOS `DNSPolicy` 对齐的解析模式 `system`/`local`/`remote`、排除域名（精确/`*.` 树/`*`）、上游解析器列表（IPv4、IPv4:port、IPv6 字面量，拒绝含空白/非法端口）、`leakProtection`、`remoteResolvers`、`autoDetectUpstream`、`askTheNetworkWhenTheRoadIsDark`、`machineResolvers`；`decision(for:)`、`addressing(for:)`、`remoteFallbackReason`、wire map 双向兼容（未知字段回落默认值）。
  - `DnsQuery.questionName` 从 DNS 查询载荷解析问题域名（拒绝压缩指针/越界，malformed 回退原目标）。
- 修改 `GatewayConfig`（`GatewaySettings.kt`）：以 `dnsPolicy: DnsPolicy` 取代旧的单一 `nameserver` 字段；`UdpFlow.kt` 仅对目的端口 53 的 UDP 查询应用策略——排除域名保持原系统解析器，`Forward(resolver)` 使用配置的上游解析器，无配置或非 DNS UDP 保持原目标；回包仍以原远端地址/端口写回客户端；非 DNS UDP 不再被重写。
- 修改 `GatewaySection.kt`（`GatewayForm`）：新增 DNS 模式、上游解析器、排除域名、防泄漏开关并持久化到 SharedPreferences；新增 `exportProfileJson()` / `importProfileJson(text)`，将网关配置与 schemaVersion 2 桌面 profile 互转。
- 新增 `Android/app/src/main/java/com/sdpong/proxiroute/profile/MiniJson.kt`：不依赖 `org.json`（JVM 单测中为 stub）的轻量 JSON 解析/写出器（字符串转义、数字/布尔/null、键排序稳定）。
- 新增 `Android/app/src/main/java/com/sdpong/proxiroute/profile/ProfileExchange.kt`：
  - `ProfileDocument`/`ProfileProxy`/`ProfileRule`/`ProfileChain` 模型，规范输出 schemaVersion 2（camelCase 键）；枚举/首页可读 legacy macOS 小写与 Windows/Linux PascalCase（`ProxyConfigs`/`ProxyRules`/`ProxyChains`、`SendDomainToProxy`、`PROXY`+`ProxyConfigId` 等）。
  - 导出永不写明文密码：legacy `password` 仅作内存 `legacyPassword` 用于导入；`credentialRef`、`tls`、`auth`、规则 `clientMatch`/`outboundInterface`/未知字段保留；规则/链/文档未知字段保留。
  - `fromGateway` / `toGatewayConfig` 将 Android `GatewayConfig` 与文档互转（代理、规则 token 拆分、链、DNS 策略），支持通过 `credentials` 映射解析 `credentialRef` 密码。
- 修改 `FlowTable.kt` / `GatewayTunnelService.kt` / `MainActivity.kt`：
  - `FlowTable.killFlow(key)`：关闭并移除指定流（TCP/UDP），从活动记录中移除并写一次安全日志（不杀进程）；`FlowTable` 的 `opener` 参数改为接口 `FlowOpener` 便于测试。
  - `GatewayTunnelService` 新增 `ACTION_KILL` / `EXTRA_FLOW_KEY`，在 `onStartCommand` 中调用 `table?.killFlow(key)`；MainActivity 的网关连接列表每行新增“终止”按钮调用该 action。
  - 修改 `RuleText.kt` 将主机/端口/包名按逗号拆分为列表（与 `write` 对齐）。
- 新增 Android 单元测试：`DnsPolicyTest.kt`（8）、`ProfileExchangeTest.kt`（6）、`FlowKillTest.kt`（1），并新增三份合成 profile fixture（`profile-v2-macos.json`、`profile-legacy-macos.json`、`profile-windows-pascalcase.json`）。
- 新增 `.github/workflows/build-android.yml`：在 `ubuntu-latest` 上执行 `./gradlew :app:testDebugUnitTest :app:assembleDebug`（使用与既有工作流相同的 pinned checkout action；GitHub 端未实际触发验证）。

## 二、WP16：集成、测试账本与发布验收

- 测试账本 `MacOS/tests/logic/the_book_of_the_tests.txt` 经 `book_write` 维护：163 个测试，含 Wave3/Wave4 新增的 `wp06_stats_tests`(206)、`wp10a_httpsproxy_tests`(70)、`wp11_profile_exchange_tests`(92)、`wp12_trafficdump_tests`(273)、`proxyauth_tests`(209)、`ruleinterface_tests`(71)、`manualoverride_tests`(101)、`gateway_ipv6udp_tests`(107)，并同步 `cli_tests`(128)、`l10n_tests`(15)、`wp00_contracts_tests`(120)、`wp05_gateway_acl_tests`(105) 的新 mark。
- 完整 macOS 逻辑测试（wp00 集成树）：`./run.sh` rc=0，163 通过 / 0 失败 / 0 未构建，检查位置 8053，输出 12067 行；账本 0 丢失 / 0 缺失 / 0 无检查 / 0 变化。
- Release 构建（wp00 集成树）：`xcodebuild ... -configuration Release build` → `BUILD SUCCEEDED`。
- 暂存包签名校验（在 `/private/tmp/pr158-wave4/stage/ProxiRoute.app` 副本上执行，不改本机已装 app/扩展/helper）：
  - `scripts/embed-helper.sh` 构建并嵌入 helper 并 ad-hoc 签名 → rc=0；helper 在包含 WP05/WP14 共享文件的情况下编译通过。
  - `scripts/verify-app-signature.sh` → rc=0（app/extension/helper 均签名有效且携带所需 entitlement）。
- Android 验收：
  - `ANDROID_HOME=$HOME/Library/Android/sdk ./gradlew :app:testDebugUnitTest --offline` → BUILD SUCCESSFUL，**64 个测试全部通过（0 失败 / 0 错误）**：既有 49 个 + 新增 DnsPolicyTest 8 / ProfileExchangeTest 6 / FlowKillTest 1。
  - `./gradlew :app:assembleDebug --offline` → BUILD SUCCESSFUL；产出 `app/build/outputs/apk/debug/app-debug.apk`（20,115,131 字节）。
- 未安装/替换本机已装 app、扩展、helper；未改系统偏好；未 commit / 未 push。

## 三、未验证与风险

1. **Android 未做真机/模拟器冒烟**：当前无已连接设备（`adb devices` 为空；本机有 `probe34` AVD 但本次未启动）。`VpnService` 实际分流、killFlow 经服务消息到达运行中隧道、DNS 改写真实设备行为均仅经 JVM 单测与编译验证，未在设备上运行。
2. **Android DNS 策略范围**：仅对 UDP/53 的 DNS 查询做解析器转发/排除判断；未实现 TCP/53、DoT、DoH 改写，也未实现远端解析器经代理的 DoT 客户端与 AAAA 过滤（Android 无 macOS 的 DNS proxy provider 机制）。`GatewayConfig.nameserver` 已由 `dnsPolicy` 取代。
3. **Android profile UI**：`ProfileExchange` 完成 v2/legacy/PascalCase 解析/编码与 `GatewayForm` 方法级导入导出，但窗口尚未新增一键导入/导出按钮；Android 无 Keychain，`credentialRef` 需由调用方提供密码映射，导出只保留引用不保留明文。
4. **Android killFlow**：通过 `startService(ACTION_KILL)` 同进程消息到达运行中的 `GatewayTunnelService`；服务未运行时静默忽略；终止只移除单条流及记录，不杀进程或阻止立即重连。
5. **Android CI**：新增 `build-android.yml` 未在 GitHub Actions 上实际运行过；本地为离线 Gradle 验证（JDK 17 + Android SDK compileSdk 34）。
6. **WP16 层面**：macOS Release 构建为 arm64 本机构建（非 CI 的 universal 构建）；暂存包仅做 ad-hoc 签名校验，未做 Developer ID 签名/公证；本机旧安装包与历史记录未改动。
