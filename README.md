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

在本目录打开 PowerShell，并安装 [Android Platform Tools](https://developer.android.com/tools/releases/platform-tools)。如果 `adb.exe` 已加入 PATH，可以直接运行脚本。否则可通过 `-AdbPath` 指定：

```powershell
.\GT7-Turbo.ps1 -Mode Audit -AdbPath 'C:\Android\platform-tools\adb.exe'
```

也可以复制 `GT7-Turbo.local.example.json` 为 `GT7-Turbo.local.json`，填入本机 ADB 路径；该文件已被 Git 忽略。未使用 `-AdbPath` 时，脚本依次检查 `GT7_ADB_PATH` 环境变量、本地 JSON 配置、脚本目录下的 `platform-tools\adb.exe`，最后检查 PATH。

### 双击快捷启动

Windows 用户也可以直接双击 `GT7-Turbo.bat`，在菜单中输入编号选择功能，无需手动输入 PowerShell 命令。恢复模式支持把备份 JSON 文件拖入窗口，避免手动输入路径。完整优化和全应用编译会要求再次确认，所有运行结果及错误信息都会保留在窗口中。

启动器使用 `powershell.exe -ExecutionPolicy Bypass` 调用同目录的 PS1 文件，只对这次启动的进程生效，不修改永久执行策略。请保持 BAT、PS1 和本地 ADB 配置文件在同一目录。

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

恢复指定备份：

```powershell
.\GT7-Turbo.ps1 -Mode Restore -BackupPath '.\backups\你的备份文件.json'
```

脚本也提供 `LockRefresh`，会自动备份后写入最低和最高刷新率。本次没有把它保留开启，因为当前应用上限仍可覆盖用户设置，而且持续高刷新率可能增加耗电：

```powershell
.\GT7-Turbo.ps1 -Mode LockRefresh -RefreshRate 144
```

`Restore` 只恢复本脚本管理的三个显示设置，不是整机出厂恢复，也不会回退 Android 的 AOT 编译产物。备份文件包含设备序列号，只应保存在本机，不要公开分享。

## 公开仓库与隐私

`backups`、`full-backups`、`reports`、本地 ADB 配置和脚本目录下的 Platform Tools 均已加入 `.gitignore`。功耗报告可能包含设备序列号、应用包名和使用统计，不应手动添加到公开提交。发布前可使用 `git status --ignored` 检查这些文件是否被正确排除。

## 适用范围

脚本会拒绝非 RMX6688 或非 Android/OPlus 17 的设备。系统 OTA 后包名、设置语义和前台刷新率策略可能变化，应重新运行 `Audit` 和 `TestRefresh`，不要沿用旧结论。当前没有进行长时间熄屏待机、应用启动或游戏帧率对照测试，因此不作降温、省电、零卡顿或全局 144Hz 承诺。

## 许可与来源

本项目以 [MIT License](LICENSE) 发布。最初由 [OPlus-Turbo](https://github.com/alienofmoon/OPlus-Turbo) 提供优化思路，本仓库是针对 RMX6688 + ColorOS 17 真机测试独立维护的适配实现，不包含原项目脚本。
