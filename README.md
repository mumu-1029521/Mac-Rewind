<p align="center">
  <img src="docs/images/app-icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Mac Rewind</h1>

<p align="center"><strong>macOS 系统配置时光机</strong></p>
<p align="center">用本地快照追踪代理、DNS、启动项和应用版本变化，查看连接，按应用设置 Clash 分流。</p>

<p align="center">
  <a href="#快速体验">快速体验</a> ·
  <a href="#一键网络诊断">网络诊断</a> ·
  <a href="#网络场景">网络场景</a> ·
  <a href="#应用网络规则中心">规则中心</a> ·
  <a href="#clash-分组和独立分流">Clash 分流</a> ·
  <a href="PRIVACY.md">隐私说明</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/snapshots-dark.png">
  <img src="docs/images/snapshots.png" alt="演示模式下对比两份快照，查看代理端口、DNS 服务器、启动项和应用版本的 9 项变化">
</picture>

## 快速体验

需要 **macOS 14 或更高版本**，建议使用 Swift 6 工具链和 macOS 15 SDK。如果还没有安装 Xcode 或命令行工具，可先在终端运行 `xcode-select --install`。

项目无需账号，没有第三方包依赖。即使没有安装 Clash，也可以对比快照、查看应用连接。

```sh
git clone https://github.com/mumu-1029521/Mac-Rewind.git
cd Mac-Rewind
swift run MacRewind --demo
```

演示模式使用虚构数据和内存数据库，不采集本机配置、不连接本机 Clash，也不会改动网络设置。

- **找出变动的端口**　按 ⌘F 搜索 `8443`，查看示例 Wi-Fi 的 HTTPS 端口变化。按 Esc 清除搜索。
- **对比两天的配置**　选中最新记录，点“与基线对比”，就能看到上图中的 9 项差异，包括 Orbit Notes 从 `2.3.0` 更新到 `2.4.0`。
- **模拟恢复代理**　点“结束对比”，选中带星标的基线快照。点“示例 Wi-Fi”旁的“预览恢复…”，试试[恢复和回滚手动 HTTP / HTTPS 代理](#恢复与撤销)。
- **查看浏览器的连接**　按 ⇧⌘N 打开规则中心，展开 Orbit Browser，查看它同时使用的 Wi-Fi、本机代理和隧道连接。
- **排查断网**　刚进入演示时按 ⇧⌘D，查看 HTTPS 代理拒绝连接的提示。点“预览修复…”并确认模拟恢复，关闭结果页后自动复测。
- **切换场景**　按 ⇧⌘S 选择“工作模式”，对照 Orbit Browser 和 Tide Mail 的新连接策略，确认模拟切换后可预览撤销。

界面默认跟随系统外观。要预览深色模式，按 ⌘Q 退出后运行 `swift run MacRewind --demo --dark`。

## 普通模式与打包

退出演示后，在项目根目录运行 `swift run MacRewind`。点“创建基线快照”记录当前配置。下次遇到网络异常时，按 ⌘R 检测变化，再选中两份快照对比。

<details>
<summary>打包为可双击打开的 macOS 应用</summary>

```sh
./Scripts/build-app.sh
open "dist/Mac Rewind.app"
```

脚本使用 SwiftPM 为当前处理器架构编译 Release 版本、生成图标并在本机临时签名。生成的应用未经 Developer ID 签名或公证。

要用打包版体验演示模式，请先完全退出应用，再运行 `open "dist/Mac Rewind.app" --args --demo`。

</details>

### 查看配置变化

- **记录**　默认手动检测，也可开启“每 5 分钟采集”。定时采集仅在本次运行的主窗口打开时生效。配置有变化时才新增完整快照和差异记录。
- **对比**　按住 ⌘ 点选两条记录，左列较早，右列较晚。继续按住 ⌘ 点选其他记录可以替换第二份快照。“最新”和“最早”以当前筛选结果为准。
- **查找**　单选时，⌘F 搜索时间线。对比时，⌘F 只筛选右侧差异。点“结束对比”后，可切换“变化对比”和“完整快照”。

时间线记录的是检测时间。两次采集之间改动后又恢复原值的设置不会出现在对比结果里，也无法仅凭差异确定故障原因。

<details>
<summary>快照记录哪些配置？</summary>

| 类型 | 记录内容 | 限制 |
| --- | --- | --- |
| 代理 | 按当前网络位置的服务 UUID 区分，显示网络接口和 ID 前缀 | 仅可恢复符合条件的手动 HTTP / HTTPS 代理，详见[恢复与撤销](#恢复与撤销) |
| DNS | 每个服务显式配置的 DNS 服务器 IP 和顺序 | 未指定时可能由系统自动获取，不读取 DHCP、VPN 的实时解析器状态 |
| 启动项 | 按来源目录和文件名区分 LaunchAgents、LaunchDaemons 条目 | 只记录符合格式的条目是否存在，无法判断运行状态，也不涵盖所有登录项 |
| 应用版本 | 按应用目录和包标识区分，读取顶层应用的 Spotlight 版本元数据 | 同目录同标识取首项，元数据缺失或索引变化可能影响结果 |

</details>

### 恢复与撤销

> [!WARNING]
> 真实恢复会修改所选网络服务的代理设置，可能影响联网。开发机上尚未执行真实写入，系统授权、受管理配置及设置生效情况仍需在隔离环境验证。建议先用演示模式走完恢复和回滚流程。

仅支持**手动配置、无需认证的 HTTP / HTTPS 代理**，且网络服务和代理协议均须可用。自动配置、自动发现、需要认证、地址不完整、含未知字段或不支持的代理组合均为只读。DNS、启动项和应用版本只供查看。

1. 结束对比，单选目标快照并切到“完整快照”。基线默认显示完整内容。找到要恢复的网络服务，点“预览恢复…”。
2. 核对网络服务和代理的开关、地址、端口，确认代理可信后点“检查当前状态”，再点“继续恢复…”。演示模式下选择“确认模拟恢复”。
3. 对照结果中的目标值和回读值。要撤销时，点“预览回滚…”并重新检查、确认，也可从工具栏的“恢复备份”进入。

<details>
<summary>写入前后做了哪些检查？</summary>

1. 按服务 UUID 读取当前配置。用户确认后再次比对，状态变化时中止。将原值和目标值写入 SQLite，回读备份失败时停止。
2. 通过 [SCPreferences](https://developer.apple.com/documentation/systemconfiguration/scpreferences-ft8) 获取授权和配置锁，在锁内再次核对。只修改所选服务的[代理配置](https://developer.apple.com/documentation/systemconfiguration/scnetworkprotocolsetconfiguration(_:_:))，保留其他字段，再[提交并应用](https://developer.apple.com/documentation/systemconfiguration/scpreferencescommitchanges(_:))。
3. 打开新会话读取持久化配置。只有系统成功应用设置且回读一致时才显示成功。回读不会测试联网，也无法证明应用已开始使用该代理。
4. 部分写入时会列出原值、目标值和回读值。只有 HTTP 和 HTTPS 各自的回读值都能与操作前的值或目标值对应，且当前配置仍与回读结果一致时，才可回滚。若回读失败、配置被外部改动或处于不支持的状态，可在“恢复备份”中查看原值，到“系统设置 → 网络”中逐项核对。

</details>

## 一键网络诊断

按 **⇧⌘D** 或在菜单栏点击“网络诊断”，无需快照或 Clash。首次打开时入口在主窗口工具栏，已有快照时在侧边栏底部。

- **本机检查**　查看默认接口、网关配置、系统 DNS、隧道接口和 Clash 本机控制接口。对启用的 HTTP、HTTPS 和 SOCKS 回环代理尝试建立 TCP 连接。网关地址只表示读取到了配置，端口接受连接也不能证明外网可用。
- **测试网关**　向首个默认网关发送一次 ICMP 请求。网关可能不响应此类请求，超时后可再测试网站。
- **网站测试**　输入纯域名（如 `example.com`），点“开始测试”或按回车，检查域名解析并向指定站点根路径发送 HTTPS HEAD 请求。不会自动跟随重定向。HTTP 错误状态也能说明已收到响应。
- **预览修复**　当回环代理明确拒绝连接时，可先启动对应客户端后重新检测。对于能匹配到唯一主服务、符合[恢复条件](#恢复与撤销)的手动 HTTP / HTTPS 代理，也可预览关闭故障协议的开关，保留地址和端口。确认前请核对服务和目标值，关闭代理可能使流量改为直连。关闭结果页后自动重新检查本机，网站测试需单独发起。

## 网络场景

按 **⇧⌘S** 打开“网络场景”。场景把已接入[独立分流](#首次为应用设置独立分流)的应用组合起来，适合在工作和日常策略间切换。

1. 启动需要配置的应用，确认它们已在规则中心接入独立分流。点“新建场景”，输入名称，勾选应用并指定跟随规则、直连、策略组或节点。保存场景不会修改 Clash。
2. 在场景列表或菜单栏的“网络场景”中选中场景，核对当前策略与目标策略后确认切换。场景只影响所选应用的新连接，不会断开连接、修改共享分组、系统代理、DNS 或扩展脚本。
3. “预览撤销…”可在本次运行中撤销最近一次场景切换中已核实的变更。退出应用不会恢复原策略。编辑或删除场景也不会影响已经生效的策略。

切换前会复核所有应用。有规则、候选节点或当前选择变动时，请刷新后检查。切换逐项执行，中途失败会停止，已完成的变更会保留。结果未知的应用请在规则中心或 Clash 中另行核对。

## 应用网络规则中心

在主窗口按 **⇧⌘N** 打开规则中心，无需创建快照。首次使用时入口在工具栏，已有快照时在时间线左下角。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/rules-dark.png">
  <img src="docs/images/rules.png" alt="规则中心展开 Orbit Browser 的 4 条示例连接，显示网络接口、对端地址、Clash 分组、实际节点和收发速率">
</picture>

同一个应用可以同时使用多条路径。点应用名展开连接，再点连接前的箭头查看进程、PID、本机地址和完整的分组路径。勾选“显示其他进程”可查看无法归属到应用的连接，这些进程只读。

| 操作 | 用法 |
| --- | --- |
| 查找连接 | 按 ⌘F 搜索应用、分组、节点、进程、接口或端口。演示时可选“系统代理”并搜索 `1080`，找到 Tide Mail 的 SOCKS 连接 |
| 查看流量 | 按 ⌘R 刷新，或打开“实时流量”每 2 秒采样一次。连续采到同一连接后才会显示速率，↓ 为接收，↑ 为发送 |
| 排序 | 点击“应用”“连接”或“收发速率”表头切换顺序。筛选后，连接数只统计匹配的本机连接，速率和累计值仍按整个应用计算 |
| 菜单栏快捷操作 | 点击菜单栏的时钟图标，或在应用前台按 ⇧⌘M。可查看接口和代理、置顶常用应用、切换或撤销已接入的应用策略 |

关闭主窗口后仍可使用菜单栏。置顶只在本次运行内有效。按 ⌘Q 或在菜单栏选择“退出 Mac Rewind”可完全退出。

<details>
<summary>如何判断连接路径和流量统计是否准确？</summary>

- 系统自带的 [nettop](https://manp.gs/mac/1/nettop) 采样当前可见的已建立 TCP 连接和有明确对端的 UDP 套接字，也可能包含入站连接。`en0`、`utun3`、`lo0` 只反映本机可见的接口，无法据此确定公网出口 IP 或隧道背后的物理网卡。
- 对端下的 HTTP、HTTPS、SOCKS 标记表示 TCP 对端与[系统代理设置](https://developer.apple.com/documentation/systemconfiguration/scdynamicstorecopyproxies(_:))中的地址和端口一致。除本机 `localhost` 别名外，应用不解析代理域名。
- “Clash 分组”和“实际节点”来自 [Mihomo 活动连接](https://wiki.metacubex.one/api/#connections)。Mac Rewind 按协议、本机端点、代理入口或隧道目标匹配，能获取应用包路径时也会核对路径。只能归属到应用的记录标为“应用匹配”。“未确认”不代表直连，采样时间差、系统权限和共享进程都可能影响判断。
- 展开应用可查看本次观察期间的累计收发量。短连接和关闭前的流量可能漏计。通过本机代理时，同一段流量可能分别计入应用和代理进程，不能直接相加估算整机公网流量。

</details>

## Clash 分组和独立分流

这部分功能通过本机 Unix 套接字连接 macOS 版 Clash Verge Rev，已用 Clash Verge Rev 2.4.4 和随附的 Mihomo v1.19.17 验证。演示模式可直接练习切换和撤销。

| 你想做什么 | 入口 | 影响范围 |
| --- | --- | --- |
| 给共享分组换节点 | ⇧⌘G 打开“Clash 分组”，选择分组和目标节点或子分组 | 所有使用该组的应用，无需修改脚本或重载订阅 |
| 只为一个应用选路 | ⇧⌘N 打开规则中心，使用该应用的“新连接策略”菜单 | 仅更改该应用的独立策略，已有连接可继续走原路径 |

### 首次为应用设置独立分流

确保 Clash 处于规则模式、已开启进程识别并能接管目标流量。

1. 在“新连接策略”菜单中选“设置独立分流…”，点“预览接入…”，核对要添加的应用和路径。
2. 确认后，Mac Rewind 会修改 Clash Verge 的[全局扩展脚本](https://www.clashverge.dev/guide/script.html) `Script.js`，**影响使用该脚本的所有订阅**。程序只自动处理原版空模板和未经用户编辑的 Mac Rewind 脚本。已有自定义脚本时，可复制分流函数自行合并。
3. 在 Clash Verge 的“订阅”页点“重新激活订阅”，回到 Mac Rewind 点“重新检查”。移除规则后也需要重新激活订阅。
4. 选择跟随规则、直连、策略组或具体节点，确认切换。在目标应用中发起新请求，回到规则中心查看新连接是否匹配。要撤销切换，请在退出 Mac Rewind 前操作，退出时不会自动还原 Clash 的选择。

**切换策略不会主动断开已有连接。** 如需断开，在应用行选择“重新连接…”。确认后只断开预览中仍可核实归属的 Clash 连接，包括被当前筛选隐藏的连接。预览后新建的连接不受影响。下载、通话可能中断，是否自动重连由目标应用决定。

<details>
<summary>分组限制、切换核验与撤销</summary>

- 共享分组面板默认每 3 秒通过本机 [Mihomo 接口](https://wiki.metacubex.one/api/#proxies) 同步，可手动刷新。只有手动选择组可切换。自动测速、故障转移、负载均衡组和名称含 `%2F` 等编码片段的分组只读。切换前核对原选择和候选列表，切换后回读，可在本次窗口内撤销。
- 独立分流按应用包路径匹配内部进程，不覆盖共享服务或未由 Clash 接管的连接。默认的 [PASS 策略](https://wiki.metacubex.one/config/proxies/built-in/#pass) 会继续匹配后续规则，Clash 也可能恢复缓存的选择。更高优先级的规则、节点的 UDP 支持及进程识别都会影响实际路径。
- 规则中心或快捷面板打开时，会核对切换后能归属到该应用的新连接。只有旧连接时显示“等待新连接”，约 30 秒仍无样本时显示“未观察到新连接”。部分匹配和不匹配会单独提示。核验结果无法证明每条流量的最终出口。

</details>

## 数据与隐私

快照和恢复备份保存在本机 `~/Library/Application Support/org.macrewind.local/history.sqlite`。数据库没有额外加密，可能含内网地址、应用和启动项标识，请勿公开上传。连接和流量数据仅在内存中显示，不写入历史库。应用不发送遥测，不抓包，不读取代理密码。

普通快照和恢复备份保留 30 天。点击星标可长期保留重要快照。侧边栏齿轮菜单中的“清空历史…”会同时删除重要快照和恢复备份，无法撤销。网络场景单独保存在同目录的 `scenes.json`，可在“网络场景”中删除。已写入 Clash 的分流规则需单独移除。详见[隐私说明](PRIVACY.md)。

## 开发与贡献

项目使用 Swift、SwiftUI、SystemConfiguration、Security、CoreServices 和系统 SQLite。可用 Xcode 打开 [Package.swift](Package.swift)，选择 MacRewind 和 My Mac 运行，也可在项目根目录执行以下命令。

```sh
swift --version
swift build
swift test
```

已在 Apple Silicon、macOS 15.8 和 Command Line Tools 提供的 Swift 6.1.2 上验证。测试使用 Swift Testing、内存数据库、临时目录和虚构配置，无需管理员权限，不写入系统网络设置。可用 `swift test --filter RestoreTests` 单独验证恢复流程。

<details>
<summary>源码目录与模块职责</summary>

| SwiftPM 模块 | 主要职责 |
| --- | --- |
| [MacRewind](Sources/MacRewind) | SwiftUI 时间线、规则中心、菜单栏和确认面板 |
| [RewindCore](Sources/RewindCore) | 配置模型、字段约束、快照、备份和演示数据 |
| [Collectors](Sources/Collectors) | 读取系统配置、启动项和 Spotlight 版本信息 |
| [DiffEngine](Sources/DiffEngine) | 按稳定标识匹配配置项，比较字段变化 |
| [SnapshotStore](Sources/SnapshotStore) | SQLite 事务、去重、权限、保留期限和备份 |
| [AppNetwork](Sources/AppNetwork) | 连接与进程归属、流量统计、接口和代理地址匹配 |
| [ClashControl](Sources/ClashControl) | 分组切换、应用分流、路径核验和连接管理 |
| [Permissions](Sources/Permissions) | 系统授权及网络配置锁 |
| [RestoreEngine](Sources/RestoreEngine) | 恢复预览、冲突检测、写入、回读、回滚和模拟操作 |

</details>

欢迎提交 [Issue](https://github.com/mumu-1029521/Mac-Rewind/issues) 或 Pull Request。报告问题时，请附上 macOS 版本、复现步骤、预期结果和实际结果。涉及分流时请注明 Clash Verge Rev 和 Mihomo 版本。尽量使用演示模式截图，提交前请移除真实配置、内网地址、账号路径和授权信息。

## 许可

本项目采用 [MIT 许可证](LICENSE)。
