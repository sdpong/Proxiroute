# Wave 1 集成记录：WP02 / WP03 / WP04a / WP05

> 日期：2026-12-24  
> 集成工作树：`/Volumes/mydata/Downloads/ProxyBridge-wp00`（分支 `feature/round159-wp00-contracts`，包含 WP00 + WP01 + 本轮 WP02/WP03/WP04a/WP05 未提交改动）  
> 并行方式：四个 worker 在各自独立 worktree（`ProxyBridge-wp02`、`ProxyBridge-wp03`、`ProxyBridge-wp04a`、`ProxyBridge-wp05`）从 WP00+WP01 基线并行实现；共享文件仅 `L10n.swift` 与 `tests/logic/run.sh` 发生重叠，由集成阶段统一合并。主仓库 `ProxyBridge-src` 未改动（HEAD `187fbaf`，工作区干净）。未 commit / 未 push。

## 一、各轨道交付

### WP02：Proxy Server 来源白名单与认证
- 新增 `ProxiRoute/LocalProxyAccess.swift`：来源判定、peer 规整、Keychain serverPassword 存取、常量时间凭据校验、SOCKS5 RFC1929/HTTP Basic 应答辅助与审计文案。
- 修改 `LocalProxySettings.swift`：持久化 `accessControl: ServerAccessControl`（JSON Data；旧配置/损坏回落默认 allow/none）。
- 修改 `LocalProxyServer.swift` / `LocalProxyUDPRelay.swift`：握手前来源准入与拒绝；SOCKS5 可选 RFC1929 用户名密码；HTTP Basic 407 质询；UDP relay 按来源策略过滤。
- 修改 `LocalProxyServerView.swift`、`SettingsTabView.swift`：访问控制 UI（启用、默认策略、Allow/Deny CIDR、认证开关、用户名、密码 SecureField；密码只写 Keychain，可显式删除）。
- 新增 `tests/logic/wp02_server_acl_tests.swift`：111 项检查。

### WP03：Doctor 一键诊断与预检
- 新增 `ProxiRoute/DiagnosticsBundle.swift`：`DiagnosticsFacts` / `DiagnosticsReport` / `DiagnosticsDoctor` / `DiagnosticsRedactor` / `DiagnosticsBundle`；9 项只读检查（扩展安装/授权、gateway helper、DNS 槽位、端口冲突、profile 校验、签名/共享容器、更新通道、运行模式/启动来源）及可操作建议；JSON 报告与强脱敏（凭据、URL/查询串、域名、IP/host:port、路径等）。
- 修改 `CLIArguments.swift` / `CLIRunner.swift`：新增只读 `--doctor [path]`（stdout 或原子写文件；exit 0=无 error，1=有 error），不启动隧道、不加锁、不改配置。
- 修改 `OptionsTabView.swift`：Options 页新增 Diagnostics 卡片与“Save Diagnostics…”保存脱敏 bundle。
- 新增 `tests/logic/wp03_doctor_tests.swift`：122 项检查；构建产物 `--doctor` 只读冒烟通过（6 ok / 3 warning，敏感模式 grep 命中 0）。

### WP04a：规则试算器与匹配对照
- 新增 `ProxiRoute/RuleDryRun.swift`：纯逻辑试算器（输入进程/bundle/路径、主机/IP/解析 IP、端口、协议、程序身份开关；输出命中规则/动作/原因/默认动作/链信息）；TCP 完整复刻扩展 `findMatchingRule`（含全通配兜底），UDP 复刻 `udpRuleChoice`（程序规则优先、TCP 规则回退等），无程序身份路径复刻 `ProxyRuleEngine.decide`；支持稳定 `id/localId`。
- 新增 `ProxiRoute/RuleTesterView.swift` 并在 `ProxyRulesView.swift` 工具栏增加 “Rule Tester” sheet 入口；规则来自只读 preferences。
- 新增 `tests/logic/wp04a_ruledryrun_tests.swift`：66 项检查（859 条 ok，含与扩展 `ProxyRule.Matcher`、`udpRuleChoice`、`ProxyRuleEngine.decide` 的语义矩阵对照）。
- 语义说明：仓库扩展/校验器不支持 CIDR，试算器同样不发明 CIDR 语义；TCP 全通配兜底与网关无身份路径的差异按实际行为分别固定。

### WP05：Gateway 客户端准入与白名单
- 新增 `ProxiRoute/GatewayAccessPolicyStore.swift`：独立 UserDefaults key `gatewayAccessControl`（JSON 容错默认 enabled=false/allow）；`GatewayClientAdmission` app 侧第二道准入与安全审计。
- 修改 `GatewayProtocol.swift` / `GatewayHelperClient.swift`：协议 `version="2"`、`accessControlVersion=1`、可选 `accessPolicy`、`supportsAccessControl`、`accessPolicyFingerprint`；旧 helper 缺能力位 fail-closed。
- 修改 `helper/GatewayHelper.swift` / `helper/GatewayFilter.swift` / `scripts/build-helper.sh`：helper 校验并保存策略、应答能力位与指纹、看门狗重建显式保留策略；PF 规则：默认关闭/未设置时与旧文本逐字一致；开启时本机放行最前，denied 生成前置 `no rdr/no nat`，`defaultPolicy=deny` 收窄 `rdr/nat` 来源，末尾追加 `block drop|return in quick on <if>`；代理排除与 DNS 劫持共用来源集合。
- 修改 `GatewayController.swift` / `GatewayDataPlane.swift` / `RouteSettingsView.swift`：策略读写、更新与能力/指纹校验、生效条件含策略指纹；TCP accept 后、UDP recvfrom 后、DIOCNATLOOK 前执行准入，本机/loopback 放行，拒绝按策略审计；RouteSettings 网关卡片新增访问控制 UI。
- 新增 `tests/logic/wp05_gateway_acl_tests.swift`：105 项检查。

## 二、共享文件合并

- `L10n.swift`：在 WP00/WP01 基础上合并四轨新增 67 个唯一英→简中键（重复键如 Access Control/Default Policy/Allow/Deny 去重，值一致）。
- `tests/logic/run.sh`：
  - `localproxy_tests.swift` 源列表加入 `LocalProxyAccess.swift`、`CredentialStore.swift`、`ProxyConfig.swift`；
  - 10 个编译 `GatewayDataPlane.swift` 的既有测试源列表加入 `GatewayAccessPolicyStore.swift`；
  - 追加 `wp02_server_acl_tests.swift`、`wp03_doctor_tests.swift`、`wp04a_ruledryrun_tests.swift`、`wp05_gateway_acl_tests.swift` 注册；
  - 将四轨测试块合并到文件末尾既有 WP00/WP01 测试块之后。
- `tests/logic/the_book_of_the_tests.txt`：写入 4 个新测试条目与更新后的 `l10n_tests.swift` mark（由 `the_book.sh` 的 `book_write` 生成）。

## 三、验证记录

- 四轨新测试单跑均 rc=0：WP02 111 项、WP03 122 项、WP04a 66 项、WP05 105 项。
- 受影响既有测试全部通过：`l10n_tests`、`programshape_tests`（0 未调用函数、0 未读属性）、`localproxy_tests`、`localproxysettings_tests`、`gatewayfilter_tests`、`gateway_anchor_tests`、`gateway_tests`、`gateway_dataplane_tests`、`gateway_hotrules_tests`、`gateway_routing_tests`、`gateway_traffic_tests`、`gateway_dns_tests`、`gateway_dns_flow_tests`、`gateway_dnschannel_tests`、`gateway_dnsresolver_tests`、`gateway_flowrows_tests`、`gatewaytable_tests`、`gateway_socketguard_tests`、`ruleengine_tests`、`rule_agreement_tests`、`matcher_tests`、`udprule_tests`。
- Release 构建（集成树）：`xcodebuild -project ProxiRoute.xcodeproj -scheme ProxiRoute -configuration Release -derivedDataPath /private/tmp/pr158-wp00/build build` → `BUILD SUCCEEDED`。
- Gateway helper 独立构建（集成树）：`bash scripts/build-helper.sh /private/tmp/pr158-wp00/helper` → rc=0，`x86_64 arm64` 通用二进制。
- 完整逻辑测试（集成树）：`./run.sh` rc=0，**151 个测试通过、0 失败、0 未构建**；检查位置 6392、输出 9701 行；测试账本 0 丢失、0 缺失、0 无检查、0 变化。

## 四、未真机验证与风险

1. **未替换本机已装 app/扩展/helper**：四轨的真实系统集成冒烟（真实客户端 SOCKS5 RFC1929/HTTP Basic、GUI 点击诊断保存、规则试算 UI 交互、gateway helper root 下 `pfctl -n/load` 实际生效）未执行。
2. **PF 规则在 macOS 上的实际行为**：WP05 生成的 `no rdr/no nat`、`block drop|return in quick on <if>` 与 translation/filtering 混合 anchor 语法与拦截效果需真机 root 验证；`defaultPolicy=deny` 下未授权客户端是否仍有非代理转发路径需真机确认。
3. **WP02**：HTTP 普通（非 CONNECT）请求仍按旧实现原样转发请求头（含 `Proxy-Authorization`）给上游，可能把服务器认证头带给目标站点，建议后续加固。
4. **WP03**：诊断脱敏为模式/白名单组合，固定 schema 外的自由文本若用非常规编码仍可能漏检；GUI 真实扩展/helper/DNS 槽位状态映射仍有保守回退。
5. **WP04a**：未覆盖扩展运行期的代理健康探测/链跳跳过/QUIC 阻断/UDP 首包直连路径；UI 未实际点击验证。
6. **WP05**：`clientIdentity=ipAndMAC` 与 MAC 细化在 PF/helper 侧未做二层匹配（UI 未暴露，默认 `.ip`）；看门狗重载 PF 是否丢现有连接与旧行为一致，未改变。
7. **未提交**：四个 worker worktree 与集成 worktree 均保留未提交改动；主工作树干净。
