# Wave 3 集成记录：WP06 / WP10a / WP11 / WP12

> 日期：2026-12-25  
> 集成工作树：`/Volumes/mydata/Downloads/ProxyBridge-wp00`（分支 `feature/round159-wp00-contracts`，包含 WP00–WP09 + 本轮 WP06/WP10a/WP11/WP12 未提交改动）  
> 并行方式：四条 worker 在独立 worktree（`ProxyBridge-wp06`、`ProxyBridge-wp10a`、`ProxyBridge-wp11`、`ProxyBridge-wp12`）从 WP00–WP09 集成基线并行实现；WP06/WP10a/WP12 的 worker 在完成核心实现与新增测试后达到配额上限，由主会话接管构建修复、受影响测试补跑与集成。主仓库 `ProxyBridge-src` 未改动（HEAD `187fbaf`，工作区干净）。未 commit / 未 push。

## 一、各轨道交付

### WP06：统计/活动连接升级与菜单栏吞吐图
- 新增 `ProxiRoute/StatisticsTimeline.swift`：纯逻辑时间窗口——`1s` 粒度保留 60 个桶（最近 1 分钟）、`5s` 粒度保留 120 个桶（最近 10 分钟）；按相邻样本差值计算吞吐，计数器下降按 0 处理；`StatisticsDigest` 汇总 overview 与按代理/应用/来源/规则的排行，告警类型 `proxyUnavailable`、`upstreamWaiting`、`extensionProblem`、`chainUnhealthy`、`highIdleConnections`；`ThroughputFormat` 用 POSIX 格式化速率与菜单栏文字 `↑ x B/s ↓ y B/s`。
- 新增 `ProxiRoute/StatisticsExport.swift`：CSV/JSON 导出，默认脱敏（代理→`proxy-N`/`direct`，来源→`this-machine`/`client-N`/`gateway-N`，应用→`app-N`，规则→`rule-N`，目标地址不写出；`includeNames` 只在调用方明确要求时包含应用与规则名）；键排序稳定；原子写。
- 新增 `ProxiRoute/LiveConnectionFilter.swift`：活动连接表搜索/按应用/目标/代理过滤、状态 all/active/idle（30 秒空闲阈值）、按列排序（应用/目标/代理/发送/接收/总计/空闲/连接数），空查询显示全部。
- 修改 `ProxiRouteViewModel.swift`：维护 1s/5s 两条时间线、统计摘要与告警、`onStatisticsUpdated` 通知、`exportStatisticsData`、`resetStatisticsTimeline`；活动连接行经 `LiveConnectionFilter` 过滤排序。
- 修改 `ContentView.swift`：新增 `StatisticsPageView`（吞吐图维度 总览/代理/来源/应用，1s/5s 切换，峰值、告警、四类排行、导出 CSV/JSON、重置图表，原流量表保留在下方）。
- 修改 `ProxiRouteGUI.swift`：菜单栏每秒读取 1s 窗口显示吞吐文字（只读内存窗口，不轮询、不等待）。
- 修改 `L10n.swift`（37 个新键）、`tests/logic/run.sh` 注册新测试。
- 新增 `tests/logic/wp06_stats_tests.swift`（206 检查 / 227 输出行）。

### WP10a：HTTPS 代理（到代理走 TLS）
- 新增 `ProxiRoute/ProxyTLS.swift`：`ProfileSchema.ProxyTLS` 扩展（`normalizedPinnedSHA256`、`validationErrors`、`wireObject`）；app 侧拨号器在已打开的 socket 上建立 SecureTransport TLS 会话；系统信任始终校验，可选额外固定 SHA-256 证书指纹，无跳过校验开关；SNI 默认代理主机名、可配置；`ProxyHTTPConnect` 构造/解析 CONNECT。
- 修改 `ProxyConfig.swift` / `CLIProfile.swift` / `ProxySocket.swift` / `LocalProxyUpstream.swift` / `LocalProxyServer.swift`：https 类型与 TLS 形状（CLI 读取、校验、错误信息、UDP 不走 https 提示、连接层使用 TLS）。
- 修改 `ProxyRuleEngine.swift` / `ProxyChain.swift`：https 作为 HTTP 类代理，只允许单跳或链尾，链中间拒绝；UDP 只支持 SOCKS5 提示更新。
- 修改 `ProxySettingsView.swift` / `ProxyRulesView.swift` / `ProxyCheckerView.swift` / `RuleDryRun.swift` / `ProxiRouteViewModel.swift` / `CLIRunner.swift`：https 选择、SNI 与指纹编辑/校验/试算/CLI。
- 修改 `extension/UpstreamConnection.swift` / `ChainAction.swift` / `AppProxyProvider.swift`：扩展侧 `BoundUpstreamConnection` 对 https 使用 `NWProtocolTLS`（系统信任 + 可选指纹固定），配置 wire 携带 `tls`，`connectHop` 对 https 分支校验并拒绝不支持的多跳 TLS-in-tunnel。
- 修改 `L10n.swift`（9 个新键并替换 3 个旧键）、`tests/logic/run.sh` 为相关测试补 `ProxyTLS.swift` 并注册新测试。
- 新增 `tests/logic/wp10a_httpsproxy_tests.swift`（70 检查）。

### WP11：Profile 跨平台互通与签名订阅
- 新增 `ProxiRoute/ProfileExchange.swift`：统一经 `ProfileSchema` 解码 legacy macOS（小写）、Windows/Linux（PascalCase）与 schemaVersion 2 文档；`document(from:)` 将 App 存储配置转为 v2 规范文档（不含明文密码，保留 `credentialRef`、`tls`、规则未知字段，规则/链输出与 CLI/偏好一致）；`imported(from:)` 产出新 profile 数据并将 legacy 密码/凭据迁移到 Keychain；`cliProfile(from:)` 生成 CLI 结构（保留 `credentialRef` 与内存 legacy 密码、`tls`）。
- 新增 `ProxiRoute/ProfileSubscription.swift`：Manifest `{version:1,keyId,algorithm:"ed25519",payload:base64,signature:base64,publishedAt?}`；Ed25519 验签覆盖解码后的 payload；本机 `trustedKeys`（keyId=base64 原始公钥）注入；仅 HTTPS、拒绝含 userinfo 的地址；`If-None-Match`/ETag，304 不应用；响应与配置大小/超时上限；13 类错误；显式“应用已校验配置”只新建 profile 并切换，不覆盖已有配置；`URLSession` ephemeral 拉取（HTTPS-only 重定向、超时），测试可注入 fetcher。
- 修改 `CLIProfile.swift`：接受 PascalCase 与 schemaVersion 2（走 `ProfileExchange`），保留未知策略警告与旧行为；`tests/logic/cli_tests.swift` 更新为 128 检查。
- 修改 `ProxiRouteViewModel.swift`：`exportProfileData` 输出 v2 规范文档（经 `ProfileExchange`），`importProfile` 通用解析 legacy/Windows/v2/PPX/加密。
- 修改 `OptionsTabView.swift`：签名订阅卡片（HTTPS 地址、备注、受信任公钥、检查订阅、应用已校验配置、状态/错误/ETag/发布时间展示）。
- 修改 `L10n.swift`（32 个新键）、`tests/logic/run.sh` 为 cli/wp07/wp09 测试补依赖并注册新测试。
- 新增 `tests/logic/wp11_profile_exchange_tests.swift`（92 检查 / 97 输出行）。

### WP12：Traffic dump 抓包导出（脱敏/限额）
- 新增 `shared/TrafficDump.swift`：`TrafficDumpSettings` 默认关闭、默认 header-only（`capturePayload=false`）、`redactHosts=true`、载荷前缀 16–1024 字节（默认 128）、字节上限 4KB–4MB（默认 1MB）、包数上限 1–20000（默认 1000）、时长 1–3600 秒（默认 60），`clamped()` 收敛；`TrafficDumpFilter` 按应用/主机/端口范围/源地址/规则 id 过滤；`TrafficDumpBuffer` 有界缓冲与截断原因；`TrafficDumpPCAP` classic pcap（little endian、linktype 101、raw IPv4）；`TrafficDumpJSONL` 仅元数据、主机名脱敏为稳定 token；`TrafficDumpExport` 原子写、分块（base64 512–8192 字节）与 meta；消息名 `startTrafficDump`/`stopTrafficDump`/`getTrafficDump`/`clearTrafficDump`。
- 新增 `extension/TrafficDumpRuntime.swift`：线程安全运行时（start/stop/clear/snapshot/record、响应构造）。
- 修改 `extension/AppProxyProvider.swift`：TCP/UDP 中继最小埋点（仅当 `trafficDump.isCapturing` 为真才记录，热路径关闭时早退）、provider 消息处理、停止/清空规则时清理抓包、按代理连接映射流元数据。
- 新增 `ProxiRoute/TrafficDumpView.swift` 并接入 `OptionsTabView.swift`：开关、载荷捕获开关、前缀/上限编辑、过滤器、开始/停止/刷新状态、导出 PCAP/JSONL；仅内存、从不上传。
- 修改 `ProxiRouteViewModel.swift`、`L10n.swift`（39 个新键）、`tests/logic/run.sh` 注册新测试。
- 新增 `tests/logic/wp12_trafficdump_tests.swift`（273 检查）。

## 二、集成冲突与解决

- 三条独立轨道对 wp00 基线的三方合并（base=WP00–WP09 集成文件）：`CLIProfile.swift`（wp10a+wp11）、`OptionsTabView.swift`（wp11+wp12）、`AppProxyProvider.swift`（wp10a+wp12）、`ProxiRouteViewModel.swift`（wp06+wp10a+wp11+wp12）全部 clean 合并。
- `L10n.swift`：按 key 合并四条轨道——基线 725 条，删除 wp10a 替换的 3 条旧键，追加 117 条去重新键（wp06 37 / wp10a 9 / wp11 32 / wp12 39），共 839 条；无 key 值冲突。
- `tests/logic/run.sh`：以 wp10a 版本为底（保留所有 `ProxyTLS.swift` 依赖），将 wp11 对 `cli_tests.swift`、`wp07_chainpolicy_tests.swift`、`wp09_cli_automation_tests.swift` 的依赖行与 wp10a 的 `ProxyTLS.swift` 合并（wp11 的 `ProfileExchange`/`CredentialStore` 等 + `ProxyTLS.swift`）；在文件末尾 `# The book of the tests.` 之前依次插入 wp06/wp10a/wp11/wp12 新测试块。合并后修复的依赖缺口：
  - `wp10a_httpsproxy_tests.swift` 因合并后的 `CLIProfile` 引用 `ProfileExchange`，补 `CredentialStore.swift` 与 `ProfileExchange.swift`。
  - `wp11_profile_exchange_tests.swift` 因合并后的 `CLIProfile` 引用 `ProxyTLS.validationErrors`，补 `ProxyTLS.swift`。
  - 9 条编译 `AppProxyProvider.swift` 的既有测试行（matcher/udprule/dnsremote/dnspairbook/handshake/rule_agreement/wp04a/wp04b 等）因 wp12 新增 `TrafficDumpRuntime` 引用，补 `TrafficDumpRuntime.swift`。
- 交叉语义修复（WP10a × WP11）：`ProfileExchange` 的 `document(from:)`、`imported(from:)`、`cliProfile(from:)` 三个转换补透传 `tls` 字段（`ProfileSchema.Proxy.tls` ↔ `ProxyConfigRecord.tls` / `CLIProxy.tls`），`CLIProxy` 初始化器增加 `tls` 参数，修复 `wp10a_httpsproxy_tests` 中“CLI reads an https proxy and its TLS shape”在合并树中失败的问题。
- WP10a worker 遗留编译错误修复：`extension/AppProxyProvider.swift` `connectHop` 的 `https` 分支中 `closeRelay(clientFlow, ...)` 改为 `closeRelay(flow, ...)`。
- 既有隐私守卫修复：WP10a 在 `AppProxyProvider.swift` 中新增的 https 多跳拒绝日志原本用 `proxyLabel(config)` 写出代理地址，导致 `proxyidlabel_tests.swift`（“the map of the names is the only one of them”）失败；改为 `proxyIdLabel(hop.id)`，只以代理 ID 记日志，测试恢复通过。
- `tests/logic/the_book_of_the_tests.txt`：通过 `the_book.sh` 的 `book_write` 写入 4 个新测试条目与更新后的 `cli_tests.swift`（128，新 mark）和 `l10n_tests.swift`（15，新 mark）。

## 三、验证记录

- 四轨新测试均 rc=0，且在集成树中通过：WP06 206 检查（227 输出行）、WP10a 70 检查、WP11 92 检查（97 输出行）、WP12 273 检查。
- 关键既有测试在集成树通过：`cli_tests.swift`（128 检查 / 131 输出行）、`l10n_tests.swift`（15 检查 / 2723 输出行）、`wp07_chainpolicy_tests.swift`（93）、`wp09_cli_automation_tests.swift`（230）、`programshape_tests.swift`（65 输出行）、`proxyidlabel_tests.swift`（17）以及所有编译 `AppProxyProvider.swift` 的既有测试（matcher/udprule/dnsremote/dnspairbook/handshake/rule_agreement/wp04a/wp04b）。
- Release 构建（集成树）：`xcodebuild -project ProxiRoute.xcodeproj -scheme ProxiRoute -configuration Release build` → `BUILD SUCCEEDED`。
- 完整逻辑测试（集成树）：`./run.sh` rc=0，**159 个测试通过、0 失败、0 未构建**；检查位置 7565、输出行 11513；测试账本 0 丢失、0 缺失、0 无检查、0 变化（含新增 `wp06_stats_tests.swift 206`、`wp10a_httpsproxy_tests.swift 70`、`wp11_profile_exchange_tests.swift 92`、`wp12_trafficdump_tests.swift 273`，以及更新后的 `cli_tests.swift 128`、`l10n_tests.swift 15` mark）。
- 主仓库 `ProxyBridge-src` 保持 HEAD `187fbaf`、分支 `feature/macos-dnsresolver-hermetic`、工作区干净；所有改动在 worktree 分支，未 commit / 未 push。

## 四、未真机验证与风险

1. **未替换本机已装 app/扩展/helper**：WP06 统计页/菜单栏吞吐图、WP10a 真实 HTTPS 代理 TLS 连接、WP11 真实订阅网络拉取与导入/导出 UI、WP12 扩展内抓包/导出/UI 均未在真机安装后冒烟。
2. **WP06**：统计图与告警只基于 App 已有信号（代理可用性、上游等待、扩展问题、链健康、空闲连接数），不新增扩展协议；时间线在内存中，App 重启后从零开始；CSV/JSON 导出默认不含应用/规则名与目标地址，需要名称时由调用方显式开启。
3. **WP10a**：扩展连接层只在单跳（`hops.count == 1`）时对 https 代理发起 TLS；多跳链中的 https（即使在 App 侧校验为链尾合法）会在连接时被明确拒绝并记 ERROR，不会回退明文；需要多跳 https 的场景未实现。UDP 不走 https 代理。固定指纹是系统信任之上的额外校验，没有跳过证书校验的开关。
4. **WP11**：Windows/Linux C 端未改动，尚不能读取 schemaVersion 2 文档（v2 反向互通待 C 端支持）；App 内部模型导出再导出不保留文档级未知字段、`routing`、代理 `auth`/代理级未知字段，订阅信任公钥由用户手工填写本机 trustedKeys；订阅检查只在用户点击时发生（无后台轮询），ETag 304 不应用变更。
5. **WP12**：pcap 写器为 classic pcap、linktype 101、raw IPv4，IPv6 流量不能写入 pcap（JSONL/过滤与限额仍生效）；抓包数据只保存在扩展内存中、从不上传；仅在用户主动导出时由 App 通过 `TrafficDumpExport.write` 原子写到用户选择的位置（0600）；导出经 provider 消息分块传输，受 provider 消息大小限制；抓包热路径仅在 `isCapturing` 为真时执行，其余路径早退。
