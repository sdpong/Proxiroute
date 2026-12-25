# WP01：凭据进 Keychain 与导出加密

> 日期：2026-12-24  
> 基线：`187fbafe3a2e52ce7f4a1a1fdb27db652739313e` + WP00 契约  
> 工作树：`/Volumes/mydata/Downloads/ProxyBridge-wp00`（分支 `feature/round159-wp00-contracts`，主工作树未动）

## 一、改了什么

1. **ProxyConfig 拆分与持久化脱敏**
   - 新增 `MacOS/ProxiRoute/ProxiRoute/ProxyConfig.swift`：`ProxyConfigRecord`（在 ViewModel 中以 `typealias ProxyConfig = ProxyConfigRecord` 保留原类型名）。
   - `password` 只存在于内存；`encode` 永不写出，旧 JSON 的 `password` 只通过 `legacyPasswordWasPresent` 标记供迁移。
   - 持久化新增 `credentialRef: CredentialRef?`（WP00 契约）。
   - `ProxySettingsView` 保存时沿用已有 `credentialRef`，编辑密码时更新同一 Keychain 项，清空密码时删除对应项。

2. **凭据存储**
   - 新增 `MacOS/ProxiRoute/ProxiRoute/CredentialStore.swift`：
     - `CredentialStoring` 协议、`KeychainCredentialStore`（`SecItemAdd/Update/CopyMatching/Delete`，generic password，`kSecAttrAccessibleAfterFirstUnlock`）。
     - `ProxyCredentialVault`：旧偏好/快照迁移、读取回填、保存、清除、导入处理与批量迁移。
   - `ProxiRouteViewModel`：
     - 启动时 `migrateStoredProxyCredentials()` 迁移 `proxyConfigs` 与所有 `profile.<name>.proxyConfigs`；只在全部成功时重写偏好（失败保留旧数据避免丢密码）。
     - `loadProxyConfig()` 通过 `credentialRef` 从 Keychain 回填内存密码；`add/update/removeProxyConfig` 同步 Keychain。
     - `importProfile` 对明文密码生成新 `credentialRef` 并写入 Keychain；对只带 `credentialRef` 的导入项在本机可解析时复制为独立 Keychain 项（避免两个 profile 共用同一项互相影响），不可解析则清掉 ref 等用户重录。
     - 新增 `exportEncryptedProfileData(_:passphrase:)`。
   - 新增 `MacOS/ProxiRoute/ProxiRoute/ProfileEncryption.swift`：
     - 导出格式 `proxiroute-encrypted-profile` v1，PBKDF2-HMAC-SHA256（默认 120,000 次）+ AES-GCM；支持识别、解密、错误口令/篡改拒绝。
   - `ProxiRouteGUI`：导出时弹口令框（留空=脱敏 JSON，非空=加密）；导入加密文件时询问口令并显示失败原因；新增文案已加入 `L10n`（英文/简体中文）。
   - 导出 `exportProfileData` 统一经过 `exportedProxyConfigs`：正常路径重新编码去掉密码，异常路径也会剥离 `password`/`Password` 键。

3. **CLI**
   - `CLIProxy` 新增 `credentialRef`，保留旧明文 `password` 解码为内存兼容；`password` 改为可写以回填。
   - `CLIRunner.loadProfile`：读取保存的 profile 前先迁移偏好中的明文；加载后通过 Keychain 回填 `credentialRef` 对应密码；`--profile -` 的旧明文 profile 仅在内存中使用，不落盘。

4. **DNS relay 明文凭据修复（WP00 指出的阻断项）**
   - 新增 `MacOS/ProxiRoute/shared/DNSRelayBroker.swift`：
     - `DNSRelayBrokerServer`：绑定 `127.0.0.1` 随机端口，随机 24 字节 token，串行队列 `poll+accept`，单请求校验 token 后返回内存中的 relay wire JSON；`stop()` 关闭监听。
     - `DNSRelayBrokerClient`：带超时的 loopback 客户端；`DNSRelayBrokerDescriptor` 仅含 `version/brokerPort/token/count`，不含代理地址、用户名或密码。
   - `extension/DNSRelayStore.swift`：
     - `publish(_:)` 将完整 relay wire（含密码）存入隧道进程内存并更新 broker；写入共享容器的改为 broker descriptor（JSON），权限 `0600`。
     - `readShared()` 兼容旧数组格式（仅读取），新格式通过 broker 客户端取回端点列表；连接失败保留内存缓存。
     - 新增 `withdraw()`：清空 broker 并删除 descriptor。
   - `extension/AppProxyProvider.swift`：`stopProxy` 调用 `DNSRelayStore.shared.withdraw()`。
   - `ProxiRouteViewModel`：移除 `dnsProviderConfiguration()` 中的 `dnsRelays` 明文，删除 `dnsRelayEndpoints()`（不再把密码写进系统保存的 DNS provider 配置）。
   - 兼容路径：`DNSProxyProvider` 收到 `options["dnsRelays"]` 时仍调用 `set(_:)`（旧配置/测试兼容）；测试中直接调用 `set` 的路径继续工作。

## 二、验证记录（2026-12-24）

- `wp01_credentials_tests.swift`：40 项检查通过（脱敏编码、明文迁移与幂等、失败保留、缺失项、增改清、导入隔离、加密导出/解密/错误口令/篡改拒绝）。
- `wp01_broker_tests.swift`：16 项检查通过（descriptor 编解码/校验、token 比较、启动/拉取/错误 token/更新/停止）。
- 真实 Keychain 冒烟（临时二进制调用 `KeychainCredentialStore.shared` 与 `ProxyCredentialVault`）：add/read/update/vault/remove 全部通过，测试项已删除。
- 受影响既有测试单跑：`l10n_tests`（全部断言通过，仅 book mark 因新增文案变化）、`channelsilence_tests`、`profilesafety_tests`、`cli_tests`、`relayselection_tests`（断言通过，mark 更新）、`dnsrelaystore_tests`、`dnsrelaylabel_tests` 均无失败；`programshape_tests` 死代码检查通过（0 未调用函数、0 未读属性）。
- Release 构建：`xcodebuild ... -configuration Release build` → `BUILD SUCCEEDED`。
- 完整逻辑测试：`./run.sh` rc=0，147 个测试通过、0 失败、0 未构建；检查位置 5988、输出行 8259；测试账本 `the_book_of_the_tests.txt` 无丢失、无缺失、无变化（新增 `wp01_credentials_tests.swift 40`、`wp01_broker_tests.swift 16`，并更新了 `l10n_tests` / `relayselection_tests` 的 mark 与 WP00 的 120 项登记）。
- 过程中发现并修正：`DNSRelayBroker` 的 libc 调用被测试顶层变量 `listen` 遮蔽（已全部改为 `Darwin.*` 限定）；socket/poll 等待时间改为走 `SocketTimeout.timeValue/milliseconds` 规则；`programshape_tests` 死代码检查通过（0 未调用函数、0 未读属性）。

## 三、已知限制 / 后续

- 删除 profile 目前不回收其在 Keychain 中的孤立凭据项（无明文泄漏；可在后续增加引用计数清理）。
- DNS provider 读取共享容器 descriptor 后连接 tunnel provider 的 loopback broker；本次仅完成逻辑测试 + 构建，**未替换本机已装 app/扩展做真机 DNS 远程解析冒烟**（需用户明确同意安装新构建后验证）。
- 旧版本遗留的数组格式 `dns_relay.json` 在新隧道启动 publish 后会被 descriptor 覆盖；未启动新构建前旧文件仍可能存在（新版本不会读取其明文作为正常路径之外的持久来源）。
