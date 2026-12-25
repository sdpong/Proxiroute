# WP00：共享契约、Profile vNext 与只读 Spike 结论

> 日期：2026-12-24  
> 基线：`187fbafe3a2e52ce7f4a1a1fdb27db652739313e`  
> 分支/工作树：`feature/round159-wp00-contracts`（`ProxyBridge-wp00`，主工作树未动）  
> 状态：WP00 契约冻结；后续工作包实现必须沿用这里的字段名与 wire 名，不再改名。

## 一、冻结的文件

| 文件 | 内容 |
|---|---|
| `MacOS/ProxiRoute/shared/CredentialRef.swift` | `CredentialRef`、`CredentialRef.Kind`、account 约定、`isValid`/`storageKey` |
| `MacOS/ProxiRoute/shared/AccessControlPolicy.swift` | `AccessControlPolicy`、`GatewayAccessControl`、`ServerAccessControl`、`ServerAuthenticationPolicy`、`AccessClientRule`、CIDR/MAC 归一化与判定 |
| `MacOS/ProxiRoute/shared/RuleTelemetry.swift` | `RuleTelemetry.Record`、`Snapshot`、`Batch`、`Source`、`Wire` 消息/日志标记 |
| `MacOS/ProxiRoute/shared/ChainPolicy.swift` | `ChainPolicy` 及策略、粘滞、失败回退枚举 |
| `MacOS/ProxiRoute/shared/ProfileSchema.swift` | vNext profile 文档模型、旧 macOS/Windows 迁移、未知字段保留、`ProfileJSONValue` |
| `MacOS/tests/logic/wp00_contracts_tests.swift` | 120 项契约与迁移检查（已登记到 `run.sh`） |

Xcode 工程对 `shared/` 使用 `PBXFileSystemSynchronizedRootGroup`，新文件自动进入 app/extension；`run.sh` 会把 `shared/*.swift` 编入每个逻辑测试。契约文件只用 `Foundation`（`AccessControlPolicy.swift` 另用 `Darwin` 做 `inet_pton`/`inet_ntop`），不引入 AppKit / NetworkExtension。

## 二、四条只读 Spike 结论

> 执行方式：4 条 explore 子任务并行启动；Spike 3、4 由子任务完成；Spike 1、2 因子任务服务商用量上限中断，由主线按同一只读范围补完。全程未修改任何文件，未触达用户偏好。

### Spike 1：Keychain 与凭据路径（主线补完）

- 现状存储：
  - `ProxiRouteViewModel.ProxyConfig` 字段 `id/name/type/host/port/username/password/sendDomain/sendAppId`（`ProxiRouteViewModel.swift:333-382`）；含明文密码的 JSON `Data` 存于 UserDefaults `proxyConfigs` 与 `profile.<name>.proxyConfigs`（`:1584-1591`、`:1691-1712`、`:1982-1987`）。
  - `.pbprofile` 导出直接带 `proxyConfigs`（含 `password`），导入原样写回（`:1893-1973`）；`CLIProxy` 也读明文 `password`（`CLIProfile.swift:5-32`）；PPX 导入同样产出明文（`PPXImporter.swift:188-203`）。
  - **高风险缺口**：`extension/AppProxyProvider.swift:1655-1673` 把所有规则选中的 SOCKS5 代理写进 `dns_relay.json`，`DNSRelayStore.swift:99-150` 的 wire 包含 `username` 与 `password`，文件位于 App Group 共享容器。WP01 只改 profile/UserDefaults 不够，必须一并处理这条明文落盘路径（待实测：extension/DNS provider 是否有 Keychain 访问组权限；否则需本机凭据代理/加密文件方案）。
- App/CLI → extension 传递：
  - 启动 options（`tunnelStartOptions`，`:2340-2365`）与 `setProxyConfigs` 消息（`:7441-7460`）都带 `proxyPassword`；CLI 同理（`CLIRunner.swift:1054-1061`、`:957-962`）。extension 只在内存 `storedProxyConfigs` 保存（`AppProxyProvider.swift:1580-1610`），`clearConfig` 清空；extension 不需要直接访问 Keychain，前提是 App/CLI 在发消息前解密。
  - CLI 与 App 是同一个可执行文件，没有独立二进制；CLI 通过 bundle id `com.sdpong.ProxiRoute` 的 `CFPreferencesCopyAppValue` 读 profile（`CLIProfile.swift:63-69`）。Keychain 可用性在 ad-hoc 签名/每次重建签名变化下需真机验证（无 Developer ID；app 默认不沙盒，可设置 `PROXIROUTE_APP_SANDBOX=1`）。
  - `LocalProxySettings` 目前没有认证字段（`LocalProxySettings.swift:11-98`），`LocalProxyServer.swift:264-271` 明文写“no authentication”。
- 冻结的 `CredentialRef` 字段：
  `version`, `provider`（默认 `"keychain"`）, `service`（默认 `"com.sdpong.ProxiRoute.credentials"`）, `account`, `kind`（`proxyPassword`/`proxyToken`/`serverPassword`/`subscriptionToken`/`authenticationURLToken`/`generic`）, `label`（非敏感显示名）。
  account 约定：`kind.ownerId.itemId`（`CredentialRef.make`），不包含 profile 名称，避免改名失效；`isValid` 要求 version>0 且 provider/service/account 非空。
- WP01 最小改动面：新增 Keychain 存储实现；`ProxiRouteViewModel` 的 `ProxyConfig` 与保存/读取/导出/导入/切换 profile；`ProxySettingsView` 编辑器；`CLIProfile` 与 `CLIRunner.proxyMessages`；`PPXImporter`；`DNSRelayStore`/`RelaySelection`（relay 明文路径）；`LocalProxySettings`（为 WP02 预留）。迁移必须读取旧 `password`、首次保存写入 Keychain 后从偏好/导出中移除明文，且不把凭据打进日志。

### Spike 2：扩展热路径埋点（主线补完）

- 匹配入口：
  - 本机 TCP：`AppProxyProvider.swift:2245` 调用 `findMatchingRule(...)`，`2266-2385` 按 `DIRECT/BLOCK/proxy/chain` 分流；UDP：`2475` 调用 `findMatchingUDPRule(...)`，`2492-2577` 分流。extension 有自己的 `ProxyRule`/`Matcher` 实现（`AppProxyProvider.swift:10-35` 等），与 app 侧 `ProxyRuleEngine.swift` 是两套实现（规则一致性已有 `rule_agreement_tests` 守护）。
  - 网关数据面（app 侧 `GatewayDataPlane.swift`/`GatewayRouting.swift`）和 `LocalProxyServer.swift` 都调用 `ProxyRuleEngine.decide`，因此 telemetry 需要同时覆盖 extension、gateway、server 三个来源。
- 稳定 ID 缺口：`AppProxyProvider.ProxyRule` 只有 `ruleId: UInt32`（序号，不稳定）；`RuleManager.rulePayload`（`RuleManager.swift:267-278`）只发 6 个字段并丢弃 `localId`。WP04b 必须先把 `ProfileSchema.Rule.id` 作为规则 wire 字段 `id`/`ruleID` 下发并让 extension 保存，否则命中统计无法归属规则、编辑/重排后会漂移。
- 统计/通道现状：
  - 扩展通过 `ProviderDiagnostics.note` 发 `FlowOpen/FlowEnd/Flows/FlowLive/ProxyTotals` 统一日志行（`AppProxyProvider.swift:1363-1487`），每秒一次 timer（`:1539-1568`）；`LiveFlowRegistry` 用 `NSLock` 保护 entries，按连接累计字节（`LiveFlowRegistry.swift:1-120`）。
  - `getLogs` provider 消息每秒轮询（`ProxiRouteViewModel.swift:5625-5665`）；ad-hoc 签名构建系统拒绝 provider channel，app 改为跟统一日志（`UnifiedLogTail`），所以规则命中 telemetry 不能只依赖 `sendProviderMessage`，必须同时支持 `RuleTelemetry.Wire.logLinePrefix = "RuleHits"` 的统一日志回退；`RuleTelemetry.Wire.batchMessage = "ruleTelemetryBatch"` 用于有 channel 时的批量消息。
- 热路径约束与埋点建议：
  - 埋点放在每次 flow 的“动作决定之后”一次，不做每包计数；UDP 以会话/首次流为单位；不要在持有 `proxyLock`/`rulesLock` 时做日志或 JSON 编码。
  - 内存聚合 key 至少含 `ruleID`，维度 `process`（本机）、`host`、`port`、`transport`、`source`、`client`（网关/服务器）；批量上报节流建议 ≥1s（`minimumReportInterval = 1.0`），单批 ≤256 条、快照上限 5000 条、记录丢弃数写入 `droppedRecords`。
  - 规则删除/重排/清空规则时重置或保留旧键并在 UI 按 `ruleID` 关联；规则无命中不产生记录；`firstHitAt`/`lastHitAt` 使用 Unix epoch 秒，便于跨进程。
- 冻结的 `RuleTelemetry` 字段：
  - `Record`: `ruleID`, `ruleIndex?`, `process?`, `host?`, `port?`, `transport?`, `source`（`local`/`gateway`/`server`）, `client?`, `hits`, `firstHitAt?`, `lastHitAt?`。
  - `Snapshot` / `Batch`: `version=1`, `sessionID`, `generatedAt`, `records`, `droppedRecords`（缺省 0）。
  - `Wire`: `getRuleTelemetry`, `resetRuleTelemetry`, `ruleTelemetryBatch`, `logLinePrefix = "RuleHits"`。

### Spike 3：PF / helper 客户端过滤（子任务完成）

- helper 分工：`GatewayFilter.swift:181-322` 生成 PF 规则文本；`GatewayAnchor.swift:156-200` 写 anchor 并 `pfctl -a com.apple/proxiroute -f` 加载；`GatewayRulesPlan.swift:18-78` 决定地址变化时恢复/重建规则；`GatewayHelper.swift:637-828` 处理 `enable`、`:1118-1207` 看门狗、`:1223-1323` 恢复；`GatewayRulesKeeper.swift:31-117` 防抖（2 次丢失、30s 节流、1800s 不信任）。
- 现有来源限制只有接口子网：`GatewayFilter.swift:216-241`（DNS/Web `rdr pass from <subnet>`）与 `:311-320`（`nat from <subnet>`），无白名单/黑名单/block，无 MAC 读取结构；`GatewayDataPlane.swift:1340-1357`、`1041-1055` 拿到客户端 IP/端口后直接 `lookup`，没有准入判断。
- 最早拒绝位置：PF 层收窄 `rdr`/`nat` 来源可覆盖 DNS 劫持和非 Web NAT 直出；只改 app/helper 层拦不住已被 `nat` 直出的流量。注意现有 `rdr pass` 语义与 `gateway_anchor_tests.swift:110-129` 断言 anchor 只有 translation 规则、无 `block/pass/match` 的约束冲突；PF 重载是否丢现有连接代码注释矛盾，**待真机实测**。
- 配置与协议：`GatewayProtocol.Request` 全 optional 字段（`GatewayProtocol.swift:116-150`），无版本校验（`version = "1"` 只是字符串）；旧 helper 会静默忽略新增字段导致 fail-open。WP05 必须用协议版本/能力位或新命令做 fail-closed，并在 `Response` 增加策略指纹/能力位（现有 `rulesInPlace` 只查 `-> address port port`，策略变化不会让它变 false）。
- 策略恢复风险：`GatewayHelper.swift:1282-1298` 重建 `GatewayFilter.Rules` 时只复制既有字段，加策略字段必须显式带上否则看门狗恢复会丢；`GatewayTableIdentity` 只哈希 `EngineRule`，不含访问控制。
- 冻结的 `AccessControlPolicy` 字段与语义：
  - `schemaVersion=1`, `gateway`, `server`。
  - `GatewayAccessControl`: `enabled`, `defaultPolicy`（`allow`/`deny`，默认 `allow` 兼容现状）, `trustedClients`, `deniedClients`, `clientIdentity`（`ip`/`ipAndMAC`，默认 `ip`）, `rejectAction`（`drop`/`reject`）, `auditDenied`（默认 true）, `auditAllowed`（默认 false）。
  - `ServerAccessControl`: 同上去掉 `rejectAction`，另有 `authentication`（`ServerAuthenticationPolicy`: `mode` = `none`/`usernamePassword`, `username?`, `passwordRef?`）。
  - `AccessClientRule`: `cidr`（归一化：单地址补 `/32`/`/128`、主机位清零；gateway 只接受 IPv4，server 接受 IPv4/IPv6）、`mac?`（小写冒号）、`label?`（非敏感备注）。
  - 判定：`denied` 永远优先于 `trusted`，未命中按 `defaultPolicy`；`enabled=false` 放行（兼容现状）。`ipAndMAC` 且规则带 MAC 时，客户端 MAC 缺失/不匹配均不匹配。无效规则被判定忽略并由 `validationErrors()` 报告。
  - 审计只写稳定 reason code 与必要来源字段，不写代理地址/凭据/URL 敏感信息。

### Spike 4：Profile vNext 字段映射（子任务完成）

- 现状：macOS profile 无 `schemaVersion`；工作键 `proxyConfigs/proxyRules/chains/dnsEnabled/dnsPolicy` + `profile.<name>.*` 快照；导出 `.pbprofile` 顶层为 `name/trafficLoggingEnabled/closeToMenuBar/runAtStartup/dnsEnabled/dnsPolicy/proxyConfigs/proxyRules/proxyChains`（`ProxiRouteViewModel.swift:1893-1916`）；CLI `--profile -` 上限 4 MB（`CLIRunner.swift:478-492`）。
- 跨平台差异：Windows 顶层 PascalCase（`ProxyConfigs/ProxyRules/Version:"1.0"`），代理 `Id` 数字 / `Port` 字符串 / `SendDomainToProxy`，规则 `Action=PROXY` + `ProxyConfigId`、`ProcessName`、`TargetHosts`+`TargetDomains`、`IsEnabled`、`LocalhostViaProxy`；链 id/hops 数字；`proxyChains`/`proxyIds`/`ProxyConfigIds` 兼容；Linux 仅 PascalCase 且没有链/DNS 策略；macOS 当前明确拒绝 Windows layout（`CLIProfile.swift:91-93`）。Windows `PB_MAX_RULE` 与 README 的 256 不一致（`profile.h:15` 为 128），待核实；Windows README 声称跨平台但代码只读 PascalCase，待实测。
- 规则模型重复：app `ProxyRule`（`ProxyRulesView.swift:26-109`）、extension `ProxyRule`（`AppProxyProvider.swift:10-35`，wire 键 `ruleProtocol`/`ruleAction`）、gateway `EngineRule`（`ProxyRuleEngine.swift:160-183`）；`RuleManager.rulePayload`（`RuleManager.swift:267-278`）会丢弃新字段，WP04b/WP11 必须同步三处。`ProxyRule.encode` 目前故意丢 `localId`，vNext 用稳定 `id` 代替并在导出时保留。
- 设备级不纳入 profile：`runtimeMode`、`localProxySettings`、`routeSettings.outboundInterface/proxyUDP/localNetworkDirect`、`gatewayEnabled/gatewayInterface`、语言/日志级别/`keepProxyRunningInBackground`/`runAtStartup`（注：`runAtStartup` 仍在旧导出里，vNext 保留兼容字段但语义归 app 级）；规则命中统计、临时覆盖、健康缓存不入 profile。DNS 开关/策略按现有行为纳入 profile。
- 冻结的 `ProfileSchema` 字段（schemaVersion 2；旧版缺失按 v1 迁移）：
  - 顶层 canonical：`schemaVersion`, `name`, `proxyConfigs`, `proxyRules`, `proxyChains`, `dnsEnabled`, `dnsPolicy`, `trafficLoggingEnabled`, `closeToMenuBar`, `runAtStartup`, `routing`（`globalMode`/`globalProxyId`，可选；设备级旧值可由 WP11 迁移），以及未知顶层字段 `additionalFields`（编码回原位置）。
  - `Proxy`: `id`, `name`, `type`, `host`, `port`, `username?`, `credentialRef?`, `sendDomain`, `sendAppId`, `auth?`（`method` = `none`/`basic`/`digest`/`ntlm`/`kerberos`/`externalURL`, `authenticationURL?`）, `tls?`（`serverName?`, `trust` = `system`/`pinned`, `pinnedCertificateSHA256[]`）, 以及未编码的 `legacyPassword?`（只从旧 `password` 读出供迁移，永不写出），未知字段保留。
  - `Rule`: `id`（稳定；读取旧 `localId`/`Id`，缺失生成）, `name`, `comment`, `processNames`, `targetHosts`, `targetPorts`, `protocol`（原 `ruleProtocol` 键映射为 `protocol`）, `action`, `enabled`, `outboundInterface`, `clientMatch?`（`addresses[]`, `subnets[]`, `macs[]`；空/缺失=不限客户端；本机流量忽略，网关/客户端生效）, 未知字段保留。
  - `Chain`: `id`, `name`, `proxies[]`（读取 `proxies`/`proxyIds`/`ProxyConfigIds`，编码只写 `proxies`）, `policy?`（`ChainPolicy`：`schemaVersion`, `strategy` = `chain`/`failover`/`loadbalance`, `sticky` = `none`/`process`/`destination`（兼容 `pid`→`process`）, `weights`, `skipUnhealthy`, `probeInterval?`, `probeTimeout?`, `onAllUnhealthy` = `tryAll`/`direct`/`fail`）, 未知字段保留。也兼容旧扁平 `strategy/sticky/...` 键。
  - 默认/兼容策略：全部自定义 `init(from:)` 使用 `decodeIfPresent`；未知枚举回退安全默认（`strategy→chain`、`sticky→none`、`onAllUnhealthy→tryAll`、`source→local`）；未知字段通过 `additionalFields` 在编码时合并回原层；旧 `proxyIds`、`localId`、Windows PascalCase 均在迁移器/解码器兼容。
  - 版本门控：`schemaVersion > 2` 直接拒绝（`unsupportedVersion`）；旧扩展/旧 reader 不理解 `credentialRef` 或 `failover/loadbalance` 时，WP01/WP07/WP11 必须做能力检测/导出降级/拒绝，不能静默按旧语义运行。
- 兼容别名表：`proxyConfigs/ProxyConfigs`、`proxyRules/ProxyRules`、`proxyChains/ProxyChains`、`name/Name`、`id/Id/localId/LocalId`、`type/Type`、`host/Host`、`port/Port`（字符串或数字）、`username/Username`、`password/Password`、`sendDomain/SendDomainToProxy`、`sendAppId/SendAppIdToProxy`、`processNames/ProcessName`、`targetHosts/TargetHosts`+`targetDomains/TargetDomains`、`protocol/Protocol/ruleProtocol`、`action/Action`+`proxyConfigId/ProxyConfigId`、`enabled/IsEnabled`、`trafficLoggingEnabled/IsTrafficLoggingEnabled`、`closeToMenuBar/CloseToTray`、`runAtStartup/RunAtStartup`、`proxies/proxyIds/ProxyConfigIds`。

## 三、未解决风险与交接给后续 WP 的硬约束

1. **WP01（Keychain）**：`dns_relay.json` 仍落明文 `username`/`password`；必须在 WP01 一并解决或明确阻塞方案，不能只改 profile/UserDefaults。extension/DNS provider 的 Keychain 访问能力需真机验证。旧 profile 明文迁移必须幂等；ad-hoc 重建签名对 Keychain ACL 的影响需冒烟。
2. **WP01/WP11**：profile vNext 编码永不写 `password`/`legacyPassword`；只写 `credentialRef`。旧 profile 读出 `legacyPassword` 后必须先迁移 Keychain 再保存；不要覆盖旧文件造成凭据丢失。
3. **WP02/WP05**：使用冻结的 `AccessControlPolicy` 字段；gateway 侧只接受 IPv4 CIDR（`validationErrors()`），server 支持 IPv4/IPv6；`denied` 优先于 `trusted`，`enabled=false` 放行；默认 `allow` 保持兼容。新增 helper 协议字段必须 fail-closed（能力位/版本或新命令），并在 `GatewayFilter.Rules` 恢复路径保留策略字段；PF `block` 与现有 anchor 测试/顺序的冲突需真机实测后更新测试。
4. **WP04a/WP04b**：规则稳定 `id` 必须同步到 `RuleManager.rulePayload` 和 extension `ProxyRule`；命中统计在动作决定后每 flow 一次，热路径只做内存聚合/批量；ad-hoc 构建无 provider channel，必须实现 `RuleHits` 日志回退与 `getRuleTelemetry`/`ruleTelemetryBatch` 消息；`droppedRecords` 与记录上限按契约常量化。
5. **WP07**：`ChainPolicy` 默认值必须等价现有顺序链 + `ChainHealth` 跳过不可用 hop 的语义；`failover`/`loadbalance` 对旧扩展必须能力门控；探活默认 600s/8s 不变。
6. **WP11**：`ProfileSchema` 迁移器已完成旧 macOS/Windows 布局到 v2 的映射；WP11 接入 `CLIProfile`/`ProxiRouteViewModel` 时保留旧键读取兼容与未知字段；`globalProxyId` 若留在设备级 `RouteSettings`，需处理跨 profile 悬空引用（建议按 `routing` 写入/校验或回落 `DIRECT`）。
7. **测试**：`wp00_contracts_tests.swift` 已在 `run.sh` 登记（120 项检查）；新增 shared 文件会被所有逻辑测试编译，后续新增契约文件必须保持只依赖 Foundation，不引入 AppKit/NetworkExtension。

## 四、WP00 验证记录（2026-12-24）

- 契约测试：`./run.sh wp00_contracts_tests.swift` rc=0，120 项检查全部通过。
- 完整逻辑测试：`./run.sh` rc=0，145 个测试通过、0 失败、0 未构建；检查位置 5932，输出行 8184；测试账本 `the_book_of_the_tests.txt` 已写入并比对 0 差异。
- Release 构建：`xcodebuild -project ProxiRoute.xcodeproj -scheme ProxiRoute -configuration Release -derivedDataPath /private/tmp/pr158-wp00/build build` → `BUILD SUCCEEDED`（新 shared 契约自动进入 app/extension target）。
- 真实旧 profile fixture：`MacOS/tests/pbtest.pbprofile` 迁移到 schemaVersion 2（5 个代理、10 条规则、0 条链），旧明文密码可读入 `legacyPassword`，编码结果不含 `pbpass` 或 `password` 字段。
- 首次全量测试曾因 `programshape_tests.swift` 的死代码检查报告 5 个未被程序/测试引用的契约符号而失败（`decisionForServer`、`legacyVersion`、3 个 telemetry 上限常量）；已通过补充测试引用消除，`programshape_tests.swift` 单跑 rc=0，随后完整套件 rc=0。
- 主工作树 `/Volumes/mydata/Downloads/ProxyBridge-src` 未被改动（HEAD `187fbaf`、分支 `feature/macos-dnsresolver-hermetic`、工作区 0 行改动）；WP00 改动位于独立 worktree `/Volumes/mydata/Downloads/ProxyBridge-wp00` 的分支 `feature/round159-wp00-contracts`，未 commit、未 push。
- 工作台 `pr158` 的 `final_state_158.py` 仅做了本地分支兼容适配（允许同提交上的 `feature/round159-*` worktree 分支，备份 `/private/tmp/pr158-registration-backup/final_state.before-wp00.py`），适配后 `final_state_158.py`、`verify_section156_numbers_158.py`、`verify_section157_numbers_158.py` 均 rc=0；记录与台账未改动。
