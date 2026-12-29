# 真我 GT7 + ColorOS 17 安全适配

这是真我 GT7 + ColorOS 17 的专用维护项目。适配脚本提供保守优化和完整安全优化，以及显示/功耗审计、备份、可逆刷新率测试和精确恢复，不包含批量系统精简或第三方应用后台限制。备份和实测报告在本地生成，默认不纳入公开仓库。

## 实测环境

- 日期：2026-12-28
- 设备：真我 GT7，型号 RMX6688，设备代号 RE602AL1
- 系统版本：Android 17，OPlus/ColorOS V17.0.0
- 构建版本：RMX6688_17.0.2.300(CN01)
- 安全补丁：2026-12-01
- 连接方式：非 Root ADB，shell UID 2000

## 真机测试结果

| 项目 | 实测结果 | 适配处理 |
| --- | --- | --- |
| 屏幕能力 | 硬件报告支持 144、120、90、72、60、48、45、40、36、30、28.8Hz | 从实际显示信息读取，不假定只有 120Hz |
| 原始刷新率状态 | `peak_refresh_rate=144.0`，`min_refresh_rate` 未设置；活动物理和渲染刷新率均为约 120Hz | 备份时保留“键不存在”和具体数值的区别 |
| 临时 144Hz 请求 | 设置写入成功，用户最小刷新率投票变为 144Hz，但当前系统设置/通知栏界面的应用上限仍为 120Hz，活动模式没有变成 144Hz | 不宣称能全局强制 144Hz |
| OPPO 私有键 | 原值为 `null`；临时设为 `2` 后，上述界面的活动模式仍约 120Hz | 适配版不依赖该私有键，测试后已删除新增键 |
| HTMS | 测试前待机分桶返回 5，`POST_NOTIFICATION=ignore`。Android 官方说明分桶值不超过 10 时不施加待机节流，因此 5 不能解释为 restricted；restricted 的官方值为 45 | 保持原状，不强制修改分桶，也不擅自恢复成 active |
| 原项目第三方 App Shield | 原列表中的第三方目标在这台手机上均未安装 | 整项不移植，避免无意义操作 |
| 原项目系统精简 | 会命中 12 个现存组件，包括软件商店、浏览器、快应用、远程诊断、应用切换/闪念笔记、日志统计和工程测试组件 | 保守模式全部排除；完整模式只处理乐划锁屏和使用说明，其余 10 个组件保留 |
| AOT 编译 | 相机、相机扩展、相册均实际返回 `Success`；全应用批量命令会被 `com.heytap.member` 的无 APK 残留记录中断 | 保守模式只编译这三个组件；完整模式和 `CompileAll` 改为逐包执行 `speed-profile`，分别记录成功、跳过和失败，不执行 SystemUI 的全量 `speed` 编译 |
| 自动回滚 | 两轮临时刷新率测试后均恢复并验证原值 | 使用 `finally` 恢复，写入后逐项读回验证 |
| 独立备份恢复 | 从 JSON 备份恢复成功，三个刷新率键与测试前一致 | 恢复前校验设备序列号和型号 |

本次编译实测耗时：相机约 3.00 秒、相机扩展约 0.35 秒、相册约 6.33 秒。耗时和 `Success` 只说明命令兼容并执行完成，不等于已测得启动速度、拍照延迟或续航改善。

## 前一阶段保守实测改变了什么

- 对 `com.oplus.camera`、`com.android.cameraextensions`、`com.coloros.gallery3d` 执行了一次 `speed-profile` 编译。
- 所有临时刷新率变化均已恢复；最终仍为 `min_refresh_rate=null`、`peak_refresh_rate=144.0`、`oplus_customize_screen_refresh_rate=null`。
- 没有卸载、停用或启用任何软件包。
- 没有修改 HTMS、第三方应用待机分桶、动画、Wi-Fi/蓝牙扫描、广告服务或网络推荐设置。
- 没有执行 `sm fstrim`，没有 Root，没有刷写任何分区。

## 完整安全优化最终状态

本阶段完整备份、最终只读核验和汇总报告均保存在本地，不纳入公开仓库。备份显示三组动画原本已经是 `0.5`，最高刷新率原本已经是 `144.0`，网络推荐和 Wi-Fi 唤醒原本已经关闭，因此这些项目属于核验并保持，不是重复声称的新增改动。

- 动态刷新率保持 `min_refresh_rate=null`、`peak_refresh_rate=144.0`，没有锁定最低刷新率。最终读取显示状态约为物理/渲染 120Hz，前台系统界面应用上限约为 120Hz。
- 后台 Wi-Fi 扫描由原来的 `1` 改为 `0`。蓝牙后台扫描写入 `0` 后立即读回成功，但 5 秒和 15 秒时均为系统恢复值 `1`，最终保留 `1` 并记录为不支持持久关闭。
- 乐划锁屏仍为已安装状态，`enabled=0`、`suspended=true`，原有电池白名单保持不变；使用说明仍为已安装状态，`enabled=3`、`suspended=true`。二者均可通过完整备份恢复。
- HTMS 仍为分桶 `5`、通知 `ignore`，未修改分桶或正常第三方 App 的后台限制。
- `sm fstrim` 返回退出码 `0` 和 `PersistableBundle[{}]`。TRIM 与 AOT 编译是维护操作，恢复备份不会撤销它们。
- 全应用逐包 `speed-profile` 编译最终为 **530 成功、0 跳过、0 失败**，总耗时 **439.56 秒**；逐项结果保存在本地编译报告中。`com.heytap.member` 是无 APK 的 del-app 残留，不在当前用户已安装清单中，本轮没有对其反复编译。

首轮逐包运行把 ColorOS 单包编译器返回的纯文本 `Success` 误按严格格式判为失败；直接抽样确认该输出对应退出码 `0` 后，已依据每项原始输出校正最终报告。首轮原始报告和校正后的最终报告均保留在本地。脚本现已同时接受纯文本和带包名两种成功格式，并在新报告中记录编译器退出码。

首次完整优化因 ColorOS 拒绝非 Root 卸载系统 App 而触发自动回滚，随后已改为禁用/挂起回退方案；`FullRestore` 已在这次回滚后单独实测恢复成功。当前保留的是第二次完整优化的状态，没有为了再次演示恢复而撤销它。

## 保守功耗路线与 PowerAudit 基线

本阶段没有写入新的运行参数。真机审计显示自动亮度已开启、亮屏超时为 15 秒、自适应电源已启用、深浅 Doze 均已启用，动态高刷、后台 Wi-Fi 扫描和移动数据常驻等设置也处于此前确认的状态。继续强制限制后台、锁定低刷新率或重复写入会被系统恢复的蓝牙扫描键，没有新的实测收益依据，还可能影响通知和日常使用。因此保留用户选择的浅色模式、当前 AOD 和正常第三方 App 后台策略。

新增 `PowerAudit` 只读模式，把设备信息、电池状态、相关设置、显示状态、Doze 状态、本充电周期统计、耗电构成及高耗电 UID 对应的应用保存为机器可读 JSON。它不会执行 `settings put/delete`、修改 AppOps 或软件包，也不会运行 `batterystats --reset`。报告还明确记录统计范围和测量限制，避免把 Android 的模型估算当成外接功耗仪实测。

一次代表性基线采集时，手机通过 USB 供电，电量 90%，电池温度 19.3°C，所以它只是配置和累计统计基线，不是受控的断电熄屏测试。该充电周期统计中，电池供电实时时间为 1 小时 53 分 39 秒，亮屏 1 小时 13 分 7 秒，熄屏 40 分 32 秒；浅休眠 11 分 16 秒，深休眠 17 分 33 秒。Android 的放电计数为总计 550 mAh、亮屏阶段 511 mAh、熄屏阶段 39 mAh。上述数值包含不同供电和使用阶段，只能说明当前统计的主要分布，不能单独证明省电幅度或某个 App 的纯后台耗电。

后续对照应保持相近的亮度、网络、应用负载和测试时长，并记录是否供电。脚本不会清空历史统计；只有起点、统计窗口和供电状态可比时，才应比较或相减报告中的累计值。单次电量百分比变化分辨率有限，不能当作精确 mAh 测量。

## 使用方法

### 可选 Root 网络模块

`gt7-network` 目录新增 GT7 专用的 APatch/Magisk 网络模块源码，最新构建产物为 `dist/GT7-Network-v1.1.0.zip`。默认只做带备份的内核 TCP/UDP 调优，可选 Android 私人 DNS（DoT）、保留其他 RAT 位的 `auto5g`/`lte_auto`，以及事件驱动 qdisc。v1.1.0 增加需要显式确认的 MTK LTE/NR 锁频段和原值恢复，不随开机自动执行；不包含高通锁频程序、固定网络掩码、私有 smart5g 参数或 GT7 Pro 功能包。

安装、配置和恢复方法见 [GT7 Network 文档](gt7-network/README.md)。临时 Root 若在重启后失效，模块开机服务同样不会执行，因此不能保证 BBR、缓冲和 qdisc 重启后继续生效；只有 Root 管理环境在重启后仍可用时才会自动重新应用。当前模块已完成本地构建和包结构静态检查；由于本机没有可用 POSIX shell，模拟测试脚本尚未执行，也未进行真机 Root 刷入测试。

在本目录打开 PowerShell，并安装 [Android Platform Tools](https://developer.android.com/tools/releases/platform-tools)。如果 `adb.exe` 已加入 PATH，可以直接运行脚本。否则可通过 `-AdbPath` 指定：

```powershell
.\GT7-Turbo.ps1 -Mode Audit -AdbPath 'C:\Android\platform-tools\adb.exe'
```

也可以复制 `GT7-Turbo.local.example.json` 为 `GT7-Turbo.local.json`，填入本机 ADB 路径；该文件已被 Git 忽略。未使用 `-AdbPath` 时，脚本依次检查 `GT7_ADB_PATH` 环境变量、本地 JSON 配置、脚本目录下的 `platform-tools\adb.exe`，最后检查 PATH。

### 双击快捷启动

Windows 用户可以直接双击 `GT7-Turbo.bat`，无需手动输入 PowerShell 命令。

菜单由 `GT7-Turbo.ps1` 自己绘制，因此中文提示不依赖 CMD 代码页：`chcp` 设置、BAT 文件编码、`echo` 特殊字符都不会影响显示。BAT 只负责确认同目录存在 PS1，然后用 `powershell.exe -ExecutionPolicy Bypass -File ... -Mode Menu` 启动；该参数只对本次进程生效，不修改永久执行策略。

菜单提供 11 个功能入口。比较和恢复模式支持把 JSON 文件直接拖入窗口，不必手动输入路径；完整优化、全应用编译、批量停用等操作会要求再次输入 `Y` 确认；执行结果和错误信息都保留在窗口内，按回车返回菜单。

应用精简与冻结使用另一个启动器 `GT7-Debloat.bat`，菜单同样由 `GT7-Debloat.ps1` 绘制，功能说明见下文「应用精简、冻结与后台限制」。

> 维护提示：两个 PS1 必须保持 **UTF-8 with BOM** 保存。PowerShell 5.1 对无 BOM 的文件按系统 ANSI 解析，会把中文字面量读成乱码。用编辑器另存时请确认编码是「UTF-8 with BOM」。

### 命令行模式

只读审计：

```powershell
.\GT7-Turbo.ps1 -Mode Audit
```

只读功耗审计并生成基线报告：

```powershell
.\GT7-Turbo.ps1 -Mode PowerAudit
```

报告保存在 `reports\power-audit-日期时间.json`。控制台会显示电量、温度、供电状态、Doze 和亮屏/熄屏统计；完整的设置快照、耗电构成、UID 应用映射和测量限制请查看 JSON。该模式不需要先运行 `FullOptimize`，也不依赖 Root。

比较两份功耗报告：

```powershell
.\GT7-Turbo.ps1 -Mode Compare -BeforePath '.\reports\power-audit-开始.json' -AfterPath '.\reports\power-audit-结束.json'
```

`Compare` 只读本地 JSON，不连接手机，也不会修改任何状态。它会先校验型号与统计起点，起点不一致时明确标为不可相减；随后输出电量与温度、亮屏/熄屏/深休眠时长、各类放电量、组件估算和 Top UID 的前后差值，并把结果写入 `reports\power-compare-日期时间.json`。

需要注意两点：无线 ADB 的序列号是 `IP:端口`，两次会话端口不同时会被识别为「同一型号的不同无线端点」而不是不同设备；每份报告只保存前 10 个 UID，因此只在一侧出现的 UID 显示为 `n/a`，不能当作 0。

创建刷新率备份：

```powershell
.\GT7-Turbo.ps1 -Mode Backup
```

临时测试 144Hz 并自动恢复：

```powershell
.\GT7-Turbo.ps1 -Mode TestRefresh -RefreshRate 144
```

执行本次实测通过的保守编译：

```powershell
.\GT7-Turbo.ps1 -Mode Optimize
```

执行完整安全优化（自动创建完整备份，包含全应用编译和 TRIM）：

```powershell
.\GT7-Turbo.ps1 -Mode FullOptimize
```

只执行或续跑全应用逐包编译（不重复修改设置和组件状态）：

```powershell
.\GT7-Turbo.ps1 -Mode CompileAll
```

逐包报告保存在 `reports\compile-all-日期时间.json`，包含每个包的状态、编译器输出、耗时和汇总数。`Skipped` 表示包在编译前或编译期间已经没有可用 APK 路径，不与真正的编译失败混为一谈。

`CompileAll` 和 `FullOptimize` 的编译阶段均带电池温度保护：默认达到 40.5°C 时暂停，低于该值后继续；达到 42°C 时停止。若连续暂停 120 秒仍未降到暂停阈值以下，也会安全停止。阈值可通过 `-CompilePauseTemperature`、`-CompileAbortTemperature` 和 `-CompileMaxPauseSeconds` 调整。温度在每个包开始前检查，不会强杀单个正在运行的编译器；脚本也不会修改系统温控或性能调度。

同一 Windows 会话中的重复编译会被命名互斥锁拒绝，启动前还会检查设备上是否已有 `cmd package compile`。需要从另一个 PowerShell 窗口安全中止时运行：

```powershell
.\GT7-Turbo.ps1 -Mode StopCompile
```

中止不会强杀当前 ADB 包操作；当前包完成后，剩余项标为 `NotRun`，报告状态记为 `Cancelled`。温度停止记为 `ThermalStopped`，只有全部处理完毕才记为 `Completed`。运行控制文件位于 `%TEMP%\GT7-Turbo`，正常结束、中止及 PowerShell 可处理的异常退出时由 `finally` 清理。

恢复完整优化前的可逆状态：

```powershell
.\GT7-Turbo.ps1 -Mode FullRestore -BackupPath '.\full-backups\你的完整备份文件.json'
```

完整模式保留动态 144Hz，将三组动画设为 0.5 倍，关闭后台 Wi-Fi 扫描，并保持网络推荐和 Wi-Fi 唤醒关闭。脚本会尝试关闭后台蓝牙扫描并延时读回；本机实测写入 `0` 后约 5 秒即被 ColorOS 恢复为 `1`，因此保留系统值，并在报告中明确标记该非 Root 方法不能持久关闭。ColorOS 17 不允许非 Root 卸载这些系统组件时，脚本会尝试禁用和挂起乐划锁屏、使用说明；若系统均不允许，则保留组件并继续。软件商店、浏览器、快应用、远程诊断、应用切换及工程组件不在处理列表中。HTMS 的通知限制保持为 `ignore`，但不改变其原始待机分桶。

`FullRestore` 恢复设置、AppOps、组件启用/挂起状态和电池白名单。TRIM 与 AOT 编译属于系统维护操作，不能也不需要通过恢复备份撤销。

`FullRestore` **不覆盖** `GT7-Debloat` 停用的应用。如果本机存在 `debloat-state.json` 且已记录批次，脚本会在恢复结束时提示还需要运行 `GT7-Debloat.ps1 -Mode Restore`，避免误以为已经全部还原。

恢复指定备份：

```powershell
.\GT7-Turbo.ps1 -Mode Restore -BackupPath '.\backups\你的备份文件.json'
```

脚本也提供 `LockRefresh`，会自动备份后写入最低和最高刷新率。本次没有把它保留开启，因为当前应用上限仍可覆盖用户设置，而且持续高刷新率可能增加耗电：

```powershell
.\GT7-Turbo.ps1 -Mode LockRefresh -RefreshRate 144
```

`Restore` 只恢复本脚本管理的三个显示设置，不是整机出厂恢复，也不会回退 Android 的 AOT 编译产物。备份文件包含设备序列号，只应保存在本机，不要公开分享。

## 应用精简、冻结与后台限制（GT7-Debloat）

在原有优化脚本之外，新增一套独立的非 Root 应用管理层，用于按清单停用内置应用、冻结单个应用、限制后台执行，以及查看某个应用的系统事件记录：

| 文件 | 作用 |
| --- | --- |
| `GT7-Debloat.ps1` | 主脚本，10 个模式 |
| `GT7-Debloat.bat` | 双击菜单启动器，无需命令行 |
| `Debloat-Catalog.tsv` | 精简目录，`包名\|风险\|档位\|分类\|名称\|说明` |
| `Debloat-Protected.txt` | 永不触碰的保护清单，支持精确、前缀和包含匹配 |
| `debloat-state.json` | 记录每一批改动的原始状态，已被 Git 忽略 |

目录分成两档：`safe` 档只包含统计、诊断、日志、推广和快应用类组件；`optional` 档包含负一屏、媒体应用、车机互联、工具和智能卡片等会消失的功能入口。当前共 46 项，`safe` 18 项、`optional` 28 项。

双击 `GT7-Debloat.bat` 后的菜单对应关系：

| 编号 | 模式 | 说明 |
| --- | --- | --- |
| 1 | `Status` | 只读，列出目录中已安装组件的当前启用/停用状态 |
| 2 | `Health` | 检查改动是否被系统还原、试用是否到期 |
| 3 | `AppLog` | 只读，按包名筛选系统事件与崩溃缓冲区 |
| 4 / 5 | `Apply` | 应用 `Safe` 或 `Optional` 档，先写快照再改动 |
| 6 / 7 | `Undo` / `Restore` | 撤销上一批，或恢复全部已记录改动 |
| 8 / 9 | `Freeze` / `Unfreeze` | 挂起或解除挂起单个应用 |
| 10 / 11 | `BgRestrict` / `BgRelease` | 限制或恢复单个应用的后台执行 |
| 12 | `Validate` | 不需要手机，只校验目录与保护清单 |

命令行等价写法：

```powershell
.\GT7-Debloat.ps1 -Mode Status
.\GT7-Debloat.ps1 -Mode Apply -Profile Safe
.\GT7-Debloat.ps1 -Mode Apply -Profile Optional -TrialDays 3
.\GT7-Debloat.ps1 -Mode Undo
.\GT7-Debloat.ps1 -Mode Freeze -Package com.heytap.music
.\GT7-Debloat.ps1 -Mode BgRestrict -Package com.heytap.yoli
.\GT7-Debloat.ps1 -Mode AppLog -Package com.aiunit.aon
```

设计约束：

- **只停用，不卸载。** 默认执行 `pm disable-user --user 0`，被拒时回退到 `pm suspend`，仍失败则记录为失败，不删除安装包，也不清数据。
- **两层防护。** 目录中的包先对照 `Debloat-Protected.txt`，再把当前桌面、当前输入法和默认拨号动态加入保护；命中即拒绝，不提供强制跳过参数。
- **改动前有快照。** 每批改动先写入 `backups\debloat-<序列号>-<时间>.json`，再记录到 `debloat-state.json`，因此即使状态文件丢失也能据快照恢复。
- **不做自动卸载的试用。** `-TrialDays` 只记录到期时间，由 `Health` 提醒复核；本工具不会在试用结束时自动卸载应用。
- **后台限制会延迟通知。** `BgRestrict` 写入 `RUN_ANY_IN_BACKGROUND ignore`，只应对不需要及时通知的应用使用，微信、QQ 等不应设置。

这部分能力来自对两个开源项目的思路借鉴，**未复制任何代码**：[op-debloat](https://github.com/ox1d3x3/op-debloat) 采用 GPL-3.0，其目录分级与保护清单结构被参考；[NaryoStudio/Debloater](https://github.com/NaryoStudio/Debloater) 没有许可证，仅参考了冻结、后台限制和按包名查日志的产品形态。两者的 Root/Shizuku 实现均未引入。

需要明确：`Apply` 的收益是减少后台任务、日志写入和功能入口，**不能解决亮屏耗电或弱 5G 覆盖**。实测夜间待机约 0.35%/小时、深休眠约 98.5%，已无可通过精简组件明显改善的项目。

## 公开仓库与隐私

`backups`、`full-backups`、`reports`、`debloat-state.json`、本地 ADB 配置和脚本目录下的 Platform Tools 均已加入 `.gitignore`。功耗报告可能包含设备序列号、应用包名和使用统计，不应手动添加到公开提交。发布前可使用 `git status --ignored` 检查这些文件是否被正确排除。

## 适用范围

脚本会拒绝非 RMX6688 或非 Android/OPlus 17 的设备。系统 OTA 后包名、设置语义和前台刷新率策略可能变化，应重新运行 `Audit` 和 `TestRefresh`，不要沿用旧结论。当前没有进行长时间熄屏待机、应用启动或游戏帧率对照测试，因此不作降温、省电、零卡顿或全局 144Hz 承诺。

## 许可与来源

本项目以 [MIT License](LICENSE) 发布。最初由 [OPlus-Turbo](https://github.com/alienofmoon/OPlus-Turbo) 提供优化思路，本仓库是针对 RMX6688 + ColorOS 17 真机测试独立维护的适配实现，不包含原项目脚本。
