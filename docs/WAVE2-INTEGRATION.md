# Wave 2 集成记录：WP04b / WP07 / WP08 / WP09

> 日期：2026-12-25  
> 集成工作树：`/Volumes/mydata/Downloads/ProxyBridge-wp00`（分支 `feature/round159-wp00-contracts`，包含 WP00–WP05 + 本轮 WP04b/WP07/WP08/WP09 未提交改动）  
> 并行方式：四条 worker 在独立 worktree（`ProxyBridge-wp04b`、`ProxyBridge-wp07`、`ProxyBridge-wp08`、`ProxyBridge-wp09`）从 WP00–WP05 集成基线并行实现；集成阶段以三方合并处理重叠文件并手工解决冲突。主仓库 `ProxyBridge-src` 未改动（HEAD `187fbaf`，工作区干净）。未 commit / 未 push。

## 一、各轨道交付

### WP04b：规则命中统计与规则列表展示
- 新增 `extension/RuleHitCollector.swift`：线程安全内存聚合（key=ruleID+process/host/port/transport/source/client），上限 `maxRecordsPerSnapshot`、`droppedRecords`，提供 snapshot/batch/日志行/reset；锁外编码与写日志。
- 新增 `ProxiRoute/RuleHitStore.swift`：app 侧多来源合并存储（幂等累计、session 切换丢弃旧会话、按 ruleID 聚合摘要 hits/lastHitAt/topProcess/topHost/droppedRecords、解析 `RuleHits <json>` 与 provider 响应、内存-only）。
- 修改 `RuleManager.swift`：`stableRuleID(of:)`（`id ?? localId ?? Id ?? LocalId ?? ""`）与 `rulePayload` 增加 `ruleID`。
- 修改 `extension/AppProxyProvider.swift`：extension `ProxyRule` 解码可选 `ruleID`（缺省 `ext:<ruleId>`）；TCP/UDP 动作决定后各记录一次本机来源命中；1 秒 flow report timer 中节流输出 `RuleHits` 日志（≥1s，≤256 条/批）；`getRuleTelemetry`/`resetRuleTelemetry` 消息；stop/clearRules 重置。
- 修改 `ProxiRouteViewModel.swift`、`ProxyRulesView.swift`：内存 `RuleHitStore` + `ruleHitSummary`；从统一日志与 poll provider 解析/合并；规则列表 Hits 列、最后命中/Top 应用/域名 tooltip、Clear Hits 按钮（不写 profile/导出）。
- 新增 `tests/logic/wp04b_rulehits_tests.swift`（57 项检查）。

### WP07：代理链策略完善与每跳健康展示
- 修改 `ProxyChain.swift`：增加可选 `policy: ChainPolicy?`（无 policy 编码形状与旧版一致，兼容 proxies/proxyIds），`wireObject()/from(wire:)/policy(fromWire:)`，策略/粘滞/回退本地化标题。
- 修改 `extension/ChainHealth.swift` / `ChainHealthProbe.swift`：`ChainPolicyState`（加权轮转游标、sticky 映射、route 选择、reset；chain/failover/loadbalance；skipUnhealthy；onAllUnhealthy tryAll/direct/fail）；探活参数按链策略计算（默认 600/8），probe 支持 timeout 并返回延迟。
- 修改 `extension/AppProxyProvider.swift`：链 policy 保存/非法告警/变化重置状态；探活定时器 15 秒唤醒按每跳 interval/timeout 判断；健康日志追加延迟 `, N ms`；TCP 链决策走 `ChainPolicyState.route`（chain 保持旧逐跳跳过语义、failover 首健康、loadbalance 加权轮转 + process/destination sticky、direct/fail 处理）。
- 修改 `ExtensionLogReader.swift`、`ProxiRouteViewModel.swift`、`CLIProfile.swift`、`CLIRunner.swift`、`ProxyChainsView.swift`、`ProxyChainTesterView.swift`：延迟/探测时间展示；wire/profile 导出/导入/CLI 携带 policy；链编辑器策略/粘滞/回退/探活间隔超时/权重与每跳健康延迟显示。
- 新增 `tests/logic/wp07_chainpolicy_tests.swift`（93 项检查）。

### WP08：Gateway 客户端身份策略与限额
- 规则模型：`ProxyRuleEngine.swift` `EngineRule.clientMatch` + `speaksAbout(clientAddress:mac:)` + `decide(...clientAddress:clientMAC:)`；`EngineRulesFromPreferences.swift` `RuleClientMatchCodec`；`ProxyRulesView.swift` app `ProxyRule.clientMatch` 与编辑器 IP/子网/MAC 输入；`RuleManager.rulePayload` 透传 `clientMatch`；extension `ProxyRule` 解码 `clientMatch`（本机流量忽略）；`GatewayTableIdentity.swift` 与 `shared/RuleListIdentity.swift` 纳入 `clientMatch`（无 clientMatch 时输出保持旧形状）。
- 网关/客户端：`GatewayRouting.swift`/`GatewayDataPlane.swift` 把客户端 IP 传入规则决策与限额；TCP/UDP 连接/会话限额；`LocalProxyServer.swift` 规则模式传 peer IP；`RuleDryRun.swift`/`RuleTesterView.swift` 支持 clientAddress/clientMAC。
- 新增 `GatewayClientPolicy.swift`：`GatewayClientLimit`/`GatewayClientLimitsStore`（`gatewayClientLimits`）、`GatewayClientNamesStore`（`gatewayClientNames`，IP→短标签）、`GatewayClientLimiter`（连接数上限，精确 IP 优先于子网）。
- `GatewayController.swift`/`RouteSettingsView.swift`/`ContentView.swift`/`ProxiRouteViewModel.swift`：限额与标签持久化/下发/编辑/展示（流量表与活动连接显示为 `IP (标签)`）。
- 新增 `tests/logic/wp08_gateway_identity_tests.swift`（151 项检查）。
- 语义边界：addresses 精确 IP、subnets IPv4/IPv6 CIDR、macs 归一化；AND 跨类、OR 类内；缺失/空=不限；本机流量忽略；客户端无 MAC 时带 macs 规则不匹配（不伪造 MAC）；限额仅实现 `maxConnections`（TCP 与 UDP 分开计数），未实现速率限制。

### WP09：CLI 自动化与本地控制接口
- 新增 `ControlChannel.swift`：`ControlChannel` 协议/权限/认证/服务端客户端；Unix socket 位于 `~/Library/Application Support/ProxiRoute/control.sock` + `control.token`；目录 0700、socket/token 0600、拒绝 symlink/非本人/组其他可写父目录；`getpeereid` 同 uid + 随机 token 常量时间比较；单行 JSON，请求 16KB/响应 4MB 上限，等待走 `SocketTimeout`。
- 新增 `CLIControl.swift`：查询优先级、`--check` 报告、JSON 编码辅助、扩展 flow 解析、文本格式化。
- 修改 `CLIArguments.swift`/`CLIText.swift`/`CLIRunner.swift`：新增 `--check`、`--json`、`--status`、`--flows`、`--kill <id>`/`--kill=<id>`、`--reload`；保留旧选项与 `--doctor [path]`；退出码 0/1/2；查询命令不取控制权；`--check` 复用 WP01 凭据回填/迁移；前台 CLI 作为控制者启动 socket server；`--list-profiles --json`、`--doctor <path> --json` 支持。
- 修改 `ProxiRouteGUI.swift` + 极小 `ProxiRouteViewModel.reloadActiveProfile()`：GUI app 控制者启动/停止控制通道，提供 status/flows/kill/reload 桥接；流轮询在隧道运行期间持续（不依赖窗口可见）。
- 新增 `tests/logic/wp09_cli_automation_tests.swift`（230 项检查）。

## 二、集成冲突与解决

- 三方合并（base=WP00–WP05 集成文件，逐 WP 合并）：
  - `ProxiRouteViewModel.swift`（4 轨）：全部 clean 合并。
  - `CLIRunner.swift`（WP07+WP09）：clean 合并。
  - `RuleManager.swift`（WP04b+WP08）：手工合并 `rulePayload`，同时保留 `ruleID`（WP04b）与 `clientMatch`（WP08）。
  - `ProxyRulesView.swift`（WP04b+WP08）：手工合并 `ProxyRule` 初始化器（ruleID + clientMatch）与 `toDict()`（保留 `id` 与 `clientMatch`），保留 WP04b Hits 列/清零。
  - `extension/AppProxyProvider.swift`（WP04b+WP07+WP08）：WP04b 与 WP07 自动合并成功，WP08 的 `ProxyRule` 初始化器冲突手工合并（同时支持 `ruleID` 与 `clientMatch`）。
- `L10n.swift`：在 Wave 1 基础上合并 Wave 2 新增 44 个唯一键（去重已有/重复键）。
- `tests/logic/run.sh`：合并四轨源列表变更（WP04b 为 8 个含 AppProxyProvider 的测试加 `RuleHitCollector.swift` 并更新 wp04a 测试行；WP08 为 10 个 gateway 测试加 `GatewayClientPolicy.swift`）及 4 个新测试注册；手工修正合并后 `wp04b_rulehits_tests.swift` 缺少的 `EngineRulesFromPreferences.swift` 与 `ProxyRuleEngine.swift` 依赖（RuleManager 现引用 `RuleClientMatchCodec`/`EngineRule`）。
- `tests/logic/the_book_of_the_tests.txt`：通过 `the_book.sh` 的 `book_write` 写入 4 个新测试条目与更新后的 `l10n_tests.swift` mark。

## 三、验证记录

- 四轨新测试单跑均 rc=0：WP04b 57 项、WP07 93 项、WP08 151 项、WP09 230 项（集成树）。
- Release 构建（集成树）：`xcodebuild ... -configuration Release build` → `BUILD SUCCEEDED`。
- 完整逻辑测试（集成树）：`./run.sh` rc=0，**155 个测试通过、0 失败、0 未构建**；检查位置 6923、输出 10455 行；测试账本 0 丢失、0 缺失、0 无检查、0 变化（含新增 `wp04b_rulehits_tests.swift 57`、`wp07_chainpolicy_tests.swift 93`、`wp08_gateway_identity_tests.swift 151`、`wp09_cli_automation_tests.swift 230`，以及更新后的 `l10n_tests.swift` mark）。
- 主仓库 `ProxyBridge-src` 保持 HEAD `187fbaf`、工作区干净；所有改动在 worktree 分支，未 commit / 未 push。

## 四、未真机验证与风险

1. **未替换本机已装 app/扩展/helper**：WP04b 命中统计/日志回退/UI 展示、WP07 链策略与真实探活/负载均衡、WP08 网关多客户端限额/标签、WP09 控制 socket GUI/CLI 实际运行均未真机冒烟。
2. **WP04b**：真正埋点来源仅 extension local；gateway/server 来源未埋点（`RuleHitStore` 支持多来源合并，但规则引擎无稳定 id 产出）；ad-hoc 无 provider channel 时“清零”仅清 app 侧，extension 累计值会在下次命中日志再次出现；日志回退只发 dirty 记录，重开 app 时安静规则计数可能不完整。
3. **WP07**：`failover` 仅依据探活 unreachable 选择候选，连接握手阶段失败不会自动重试下一候选；探活定时器 15s 唤醒，小于 15s 的间隔实际粒度约 15s；旧扩展会忽略 policy 按顺序链运行；Gateway/本地代理服务器仍按顺序链，策略暂不作用于 gateway 模式；UDP 链仍直连。
4. **WP08**：网关/本地代理服务器无可靠 MAC 来源，带 `macs` 规则对真实客户端流量不会匹配（不伪造）；仅实现连接数限额（TCP/UDP 分开计数），未实现速率限制；`shared/RuleListIdentity.swift` 为满足 identity 要求做了最小增量修改（ WP08 任务约束的显式例外）。
5. **WP09**：GUI 实际控制通道 status/flows/kill/reload 与控制 socket 真机连接未验证；ad-hoc 签名下 provider channel 不可用时 flows/kill 按设计返回 unavailable；`--reload` 对 stdin profile 明确拒绝；`--doctor <path> --json` 结构化摘要未单独运行。
