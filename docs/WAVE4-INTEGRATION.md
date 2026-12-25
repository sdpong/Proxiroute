# Wave 4 集成记录：WP10b / WP13a / WP13b / WP14

> 日期：2026-12-25  
> 集成工作树：`/Volumes/mydata/Downloads/ProxyBridge-wp00`（分支 `feature/round159-wp00-contracts`，在 WP00–WP12 基础上合入本轮 WP10b/WP13a/WP13b/WP14 未提交改动）  
> 并行方式：WP10b、WP13b、WP14 在独立 worktree（`ProxyBridge-wp10b`、`ProxyBridge-wp13b`、`ProxyBridge-wp14`）并行实现；WP13a 在 Wave4 基线同步后由独立 worktree（`ProxyBridge-wp13a`）实现。WP10b/WP14 worker 达到 Token Plan 用量上限，由主会话接管验证、补修与集成。主仓库 `ProxyBridge-src` 未改动（HEAD `187fbaf`，工作区干净）。未 commit / 未 push。

## 一、各轨道交付

### WP10b：代理认证增强
- 新增 `ProxiRoute/ProxyAuth.swift`：`ProxyAuthFailure`（稳定错误码与脱敏消息）、`ProxyAuthRedaction`（secret scrub、URL 脱敏）、`ProxyAuthHTTPHead`/`ProxyAuthHTTP`、`ProxyAuthChallengeParser`（多挑战头解析）、Basic（RFC 7617）、Digest（RFC 2617/7616：MD5/MD5-sess/SHA-256/SHA-256-sess，qop=auth 与旧无 qop，nonce/cnonce/count）、NTLM（Type 1、Type 2 解析、Type 3 NTLMv2/LMv2，含纯逻辑 MD4；不支持 NTLMv1/签名/密封/MIC，遇到则拒绝而不降级）、Kerberos（GSS/SPNEGO，`HTTP@<host>` 服务主体，能力探测与不可用时的干净失败）、`ProxyAuthTokenTemplate`（Authentication URL 模板校验与占位符替换，secret 仅运行时注入）、`ProxyAuthPolicy`（每代理认证模式与自定义标签校验）、`ProxyAuthExchange`（认证轮次状态机、401/407 诊断、最多 4 轮）、`ProxyAuthPromptBridge`（非阻塞交互式认证提示桥）。
- 修改 `ProxySocket.swift`：新增带 `ProxyAuthExchange` 的 HTTP CONNECT（明文 socket 与 TLS 会话各自支持，407/401 下一轮同方法，不回退其他方法，失败原因脱敏）。
- 修改 `LocalProxyUpstream.swift`：HTTP/HTTPS 上游 CONNECT 使用 `ProxyAuthExchange`（来自 `ProxyEndpoint.auth` 与凭据）。
- 修改 `ProxyConfig.swift`、`CLIProfile.swift`、`ProfileExchange.swift`、`ProxyRuleEngine.swift`：携带 `auth`（`ProfileSchema.ProxyAuth`）与 `authLabel`（非秘密显示标签），旧 profile 无对象时保持 Basic 行为；CLI/App 导入导出透传。
- 修改 `ProxySettingsView.swift`、`ProxyChainsView.swift`、`ProxyCheckerView.swift`、`ProxiRouteViewModel.swift`：认证方式/自定义标签/交互式提示与 401/407 诊断展示。
- 修改 `extension/UpstreamConnection.swift`、`extension/AppProxyProvider.swift`：`ProxyAuthWire` 读取并校验 `auth` 对象；扩展数据面支持 `none`/`basic`，对 `digest`/`ntlm`/`kerberos`/`externalURL` 明确拒绝（不降级到 Basic）；`externalURL` 要求 HTTPS 地址；Basic 发送受认证模式控制；错误信息不含凭据。
- 修改 `shared/ProfileSchema.swift`：`ProxyAuth` 解码遇到未知 `method` 时改为抛错（fail-closed），不再静默回落 Basic；字段名未变。
- 修改 `L10n.swift`（11 个新键）、`tests/logic/run.sh` 为相关测试补 `ProxyAuth.swift` 并注册新测试。
- 新增 `tests/logic/proxyauth_tests.swift`（209 检查 / 167 输出行）。

### WP13a：规则绑定出站网卡
- 新增 `shared/RuleInterface.swift`：接口名规范化、规则/全局优先级（规则非空优先，其次全局 Outgoing Interface，否则系统路由）、缺失接口的一次性日志 key/文案（只含接口名）、接口名校验（≤15 字符、允许字符、空合法）。
- 修改 `ProxyRuleEngine.swift`：`EngineRule.outboundInterface`、`RuleDecision.outboundInterface`，所有动作（DIRECT/BLOCK/代理/链/DIRECT 回退）携带决定规则的接口；链与 UDP 回退保留同一接口语义。
- 修改 `EngineRulesFromPreferences.swift`、`RuleManager.swift`：从偏好规则读取接口并仅在非空时写入扩展 payload（无接口时 payload/身份保持旧形状）；`ProxyRulesView.ProxyRule` 增加可选接口字段（Codable/`toDict`/`fromDict`）。
- 修改 `ProxyRulesView.swift`：规则列表动作列显示 `· <interface>` 与提示，编辑器新增 Outbound Interface 输入与校验，保存时携带。
- 修改 `RuleDryRun.swift`、`RuleTesterView.swift`、`GatewayTableIdentity.swift`、`shared/RuleListIdentity.swift`：试算/展示/表格与规则列表身份在存在接口时纳入；无接口规则身份输出不变。
- 修改 `extension/AppProxyProvider.swift`：扩展 `ProxyRule` 解码 `outboundInterface`；`makeUpstreamConnection` 接收规则接口（`RuleInterface.choice`），接口存在则绑定；规则指定接口缺失时拒绝连接并用 `warnOnce` 只记录一次原因，不静默改走其他出口；全局接口缺失保持旧的回退系统路由行为；TCP 代理/直连等路径传递决定规则的接口。
- 修改 `L10n.swift`、`tests/logic/run.sh` 注册新测试。
- 新增 `tests/logic/ruleinterface_tests.swift`（71 检查 / 71 输出行）。

### WP13b：手动临时代理覆盖（带 TTL）
- 新增 `ProxiRoute/ManualOverride.swift`：`ManualOverrideRequest`/`Catalog`/`Choice`/`Transport`，校验（TTL 范围、选择器必填、代理/链存在、链与 UDP 兼容、控制字符、进程/主机/端口语法），`ruleDictionary`/`effectiveRules`（在不修改原规则的前提下前置临时覆盖规则，稳定 id `manual-override`），`ManualOverrideState`（expiresAt、remainingTTL/remainingSeconds、isExpired、label/actionLabel），`ManualOverrideTracker`（start/tick/cancel，基于注入时间，单次到期），`ManualOverrideLog`（只含 id/计数/时间，不含代理地址）。
- 修改 `ProxiRouteViewModel.swift`：内存覆盖状态、计时器、catalog/choices、`effectiveRulesForExtension()`（只读偏好、不写回）、启动/取消/到期恢复、provider 通道推送有效规则（含 tunnel start options/pushConfiguration）、`deinit` 清理计时器。
- 修改 `ContentView.swift`：活动覆盖提示条（标签、剩余时间、投递警告、取消按钮）、启动表单与 `Manual Override...` 入口。
- 修改 `L10n.swift`（24 个新键）、`tests/logic/run.sh` 注册新测试。
- 新增 `tests/logic/manualoverride_tests.swift`（101 检查）。

### WP14：网关 IPv6 / UDP 覆盖增强
- 修改 `helper/GatewayFilter.swift`：规则支持 IPv6 机器地址/客户端子网（`addressV6`/`subnetV6`），为 IPv6 生成 `inet6` 重定向/NAT/过滤规则与 DNS 劫持；IPv6 客户端按 ACL 白名单/黑名单分 family 生成；当网卡存在 IPv6 网络但未提供监听地址时写入 fail-closed 丢弃规则，避免静默直连泄漏。
- 修改 `helper/GatewayNetwork.swift`、`GatewayAnchor.swift`、`GatewayRulesPlan.swift`、`GatewayHelper.swift`、`pfnatlook.c/.h`：IPv6 地址判断/子网解析/端口映射/数据面查询支持。
- 修改 `GatewayDataPlane.swift`、`GatewayUDPSession.swift`、`GatewayDNS.swift`、`GatewayDNSBridge.swift`、`GatewayDNSChannel.swift`、`GatewayProtocol.swift`、`GatewayController.swift`、`GatewayHelperClient.swift`、`LocalAddresses.swift`、`LocalProxySocket.swift`、`LocalProxyUpstream.swift`：IPv6 客户端与服务端端点、UDP 流键、DNS A/AAAA 双栈答案与 IPv6 上游解析、网关策略/限额/流量统计对 IPv6 生效。
- 修改 `shared/DNSParser.swift`、`shared/DNSOverTLS.swift`、`shared/AccessControlPolicy.swift`：DNS 解析/DoT IPv6 端点与地址解析（含 IPv6 字面量/端口形式）；网关 ACL 接受 IPv6 CIDR 并新增 `isIPv6CIDR`（不再限定 IPv4）。
- 修改 `L10n.swift`（1 个新键）、`tests/logic/wp05_gateway_acl_tests.swift`、`tests/logic/wp00_contracts_tests.swift`（IPv6 CIDR 校验预期更新为接受）、`tests/logic/run.sh` 注册新测试。
- 新增 `tests/logic/gateway_ipv6udp_tests.swift`（107 检查 / 96 输出行）。

## 二、集成冲突与解决

- Wave4 基线备份：`/private/tmp/pr158-157/wave4-base/`（集成前 wp00 文件）。
- 单轨文件直接以对应 worktree 版本覆盖（WP10b 的 `ProxyAuth.swift`、认证相关 14 个文件；WP14 的网关/helper/shared 22 个文件与新测试；WP13b 的 `ManualOverride.swift` 与小测试）。新增文件复制，未产生冲突。
- 三方合并的重叠文件：
  - `ProxiRouteViewModel.swift`（WP13b + WP10b）：两次 `git merge-file` 均 clean。
  - `LocalProxyUpstream.swift`（WP10b + WP14）：两次 `git merge-file` 均 clean（保留 WP10b 的 `ProxyAuthExchange` 连接流程与 WP14 的 IPv6 地址处理）。
  - `L10n.swift`（WP10b + WP13b + WP14）：按 key 合并——基线 839 条 + 36 条新键（wp10b 11 / wp13b 24 / wp14 1，无冲突）= 875 条。
  - `tests/logic/run.sh`：以 WP10b 版本为底（含所有 `ProxyAuth.swift` 依赖），追加 WP13b `manualoverride_tests` 块与 WP14 `gateway_ipv6udp_tests` 块到最终 `# The book of the tests.` 前，并为 `gateway_ipv6udp_tests` 行补 `$APP/ProxyAuth.swift`（合并后的 `LocalProxyUpstream.swift` 引用 `ProxyAuthExchange`）。
- 集成验证时更新既有测试内容/期望：
  - `wp05_gateway_acl_tests.swift` 与 `wp00_contracts_tests.swift` 中原“网关拒绝 IPv6 CIDR”的检查改为“网关接受 IPv6 CIDR（WP14）”，与新 `AccessControlPolicy` 一致。
- 测试账本：通过 `book_write` 更新 `l10n_tests.swift`（15，新 mark）、`wp00_contracts_tests.swift`（120，新 mark）、`wp05_gateway_acl_tests.swift`（105，新 mark），并新增 `proxyauth_tests.swift 209`、`manualoverride_tests.swift 101`、`gateway_ipv6udp_tests.swift 107`、`ruleinterface_tests.swift 71`。

## 三、验证记录

- 四轨新测试在集成树中通过：WP10b `proxyauth_tests.swift`（209 检查 / 167 输出行）、WP13a `ruleinterface_tests.swift`（71 检查 / 71 输出行）、WP13b `manualoverride_tests.swift`（101 检查）、WP14 `gateway_ipv6udp_tests.swift`（107 检查 / 96 输出行）。
- 关键既有测试在集成树通过：`l10n_tests.swift`（15 检查 / 2846 输出行）、`wp00_contracts_tests.swift`（120）、`wp05_gateway_acl_tests.swift`（105）、`cli_tests.swift`（128）、`wp09_cli_automation_tests.swift`（230）、`wp10a_httpsproxy_tests.swift`（70）、`wp11_profile_exchange_tests.swift`（92）、`wp08_gateway_identity_tests.swift`（151）、`wp04a_ruledryrun_tests.swift`、`wp04b_rulehits_tests.swift`、`rule_agreement_tests.swift`、`proxyidlabel_tests.swift`、`programshape_tests.swift`、`matcher_tests.swift`、`ruleengine_tests.swift`、`chain_tests.swift`、`gatewaytable_tests.swift`、`route_tests.swift` 等。
- Release 构建（集成树）：`xcodebuild -project ProxiRoute.xcodeproj -scheme ProxiRoute -configuration Release build` → `BUILD SUCCEEDED`。
- 完整逻辑测试（集成树）：`./run.sh` rc=0，**163 个测试通过、0 失败、0 未构建**；检查位置 8053、输出行 12067；测试账本 0 丢失、0 缺失、0 无检查、0 变化（含新增 `proxyauth_tests.swift 209`、`ruleinterface_tests.swift 71`、`manualoverride_tests.swift 101`、`gateway_ipv6udp_tests.swift 107`，以及更新后的 `l10n_tests.swift 15`、`wp00_contracts_tests.swift 120`、`wp05_gateway_acl_tests.swift 105` mark）。
- 主仓库 `ProxyBridge-src` 保持 HEAD `187fbaf`、分支 `feature/macos-dnsresolver-hermetic`、工作区干净；所有改动在 worktree 分支，未 commit / 未 push。

## 四、未真机验证与风险

1. **未替换本机已装 app/扩展/helper，未做真实设备冒烟**：WP10b 的真实代理服务器认证（Digest/NTLM/Kerberos/401/407 交互）、WP13a 的真实网卡绑定/断网卡行为、WP13b 的 GUI 交互与扩展实时恢复、WP14 的真实 pf/helper IPv6 数据面与回滚均未在真机上执行。
2. **WP10b**：扩展主隧道数据面只实现 `none`/`basic`；`digest`/`ntlm`/`kerberos`/`externalURL` 在扩展里明确拒绝（不会降级成 Basic），App 侧连接器（代理检查器/本地代理/CLI 上游）走完整 `ProxyAuthExchange`。NTLM 仅支持 NTLMv2/LMv2，不支持 NTLMv1/签名/密封/MIC；Kerberos 依赖本机 GSS 凭据，没有真实 KDC 端到端测试；交互式认证提示走 App 侧桥接；`shared/ProfileSchema.swift` 对未知认证方法改为解码失败（fail-closed）。
3. **WP13a**：规则接口优先级为“规则 > 全局 Outgoing Interface > 系统路由”；规则指定接口缺失时拒绝连接并按接口名只记一次日志，全局接口缺失仍按旧行为回退系统路由（保持兼容）；真实网卡热插拔与扩展绑定未真机验证；规则管理用本地 payload 栅格/扩展解码已有测试与源码守卫。
4. **WP13b**：仅覆盖本机扩展隧道路径（未接入网关/本地代理规则路径）；覆盖规则以内存形式随规则同步发送，若覆盖期间发生 profile 切换/规则 resync，扩展侧覆盖可能临时被偏好规则覆盖直到下一次推送，App 侧状态与 TTL 计时保持一致；GUI 未做真机交互。
5. **WP14**：网关 ACL 放开 IPv6 CIDR 并更新了 WP00/WP05 契约测试（属于有意契约扩展）；helper 的 C 侧 pfnatlook 与 pf 规则生成只通过逻辑测试与源码守卫验证，未在真机 pf/helper 上执行真实 IPv6/QUIC 流量；若网卡有 IPv6 而未提供监听地址，规则按 fail-closed 丢弃而不是直连；IPv6 端到端性能未实测。
