# GT7 Network v1.1.0

真我 GT7（RMX6688）+ Android 17 + ColorOS/OPlus 17 专用 Root 网络模块。模块由通用 TCP/UDP 调优、K80 Ultra 的保守开关、Turbo2 的所有权/诊断思路，以及 Android 公开 Telephony 接口重新适配而成；它不是这些模块的简单叠加。

## 先确认“临时 Root 重启后生效”的边界

本 ZIP 是 APatch/Magisk 模块包，应从 Root 管理器的模块页面安装，不是 Recovery 卡刷包，也不刷写 system、vendor 或 boot 分区。

只要重启后 APatch/Magisk 仍正常工作，`service.sh` 会在开机完成后重新应用配置。若所谓“临时 Root”在重启后已经完全失效，任何模块的 `service.sh` 都不会执行，因此 **BBR、TCP/UDP 缓冲和 qdisc 会回到内核默认值，无法保证完整功能重启后仍生效**。这属于 Root 环境本身的限制，模块不会虚假承诺常驻。

Android 私人 DNS 和 Telephony 的用户网络制式可能由系统自行持久保存，即使 Root 消失也可能保留最后一次写入；这不能替代开机服务，而且在重新取得 Root 前无法通过本模块管理或恢复。`bandlock` 写入的是基带频段配置，若基带保存该配置，同样不需要 Root 开机服务即可在重启后保持；Root 消失只影响后续读取、修改和恢复。

因此“临时 Root 修改后重启仍有效”与“所有功能都需要 Root 常驻”并不矛盾，取决于设置保存在哪里。需要每次开机重新应用的只有 BBR、TCP/UDP 缓冲、qdisc 等内核运行时项目，不能据此推断基带锁频也会自动失效。

## 默认行为

安装后默认只处理以下运行时内核参数，全部带原值备份和写后读回：

- 内核提供 `bbr` 时才切换 BBR，否则跳过。
- TCP Fast Open 只补客户端位，例如 `2 -> 3`，不会把厂商的 `3` 降为 `1`。
- 可选保留空闲后的 TCP 拥塞窗口。
- TCP/UDP 缓冲和 backlog 只升不降，保留厂商已有更高值；三元组保留原 minimum，并校正 default/max 的先后关系。
- qdisc、私人 DNS 和网络制式默认不接管。Wi-Fi 省电、私人 DNS 提供商、5G 图标、CA、VoNR 和温控均不修改。

GT7 是联发科平台，因此没有集成高通 QMI/QRTR 锁频程序。RMX5010/GT7 Pro 的图形、相机、桌面特性也不在本模块内。

v1.1.0 另有独立、默认不执行的 MTK `bandlock` 功能，详见下文“手动锁 LTE/NR 频段”。

## 安装与使用

1. 在电脑构建或取得 `dist/GT7-Network-v1.1.0.zip`，传到手机。
2. 在 APatch/Magisk 的模块页面选择该 ZIP 安装。安装器会强制检查 `RMX6688`、Android 17 和 OPlus/ColorOS 17，任一不匹配就中止。
3. 重启。默认配置位于 `/data/adb/gt7_network/config.conf`，更新模块不会覆盖它。
4. 修改配置后，在 Root 管理器中点击模块的 Action，或执行：

```sh
su -c '/data/adb/modules/gt7_network/gt7-net.sh apply --start-watch'
```

查看状态与诊断：

```sh
su -c '/data/adb/modules/gt7_network/gt7-net.sh status'
su -c '/data/adb/modules/gt7_network/gt7-net.sh diagnose'
```

`status` 和 `diagnose` 不写手机设置。日志保存在 `/data/adb/gt7_network/gt7-network.log`，开机日志为同目录的 `boot.log`。PID、FIFO 和互斥锁位于 `/dev`，不会把上次开机的旧 PID 当成当前进程。

## 配置说明

```sh
# 内核参数
SYSCTL_ENABLED=1
BBR_ENABLED=1
TCP_FASTOPEN_ENABLED=1
KEEP_CWND_ENABLED=1
BUFFER_TUNE_ENABLED=1

# 默认关闭；1 为启用事件驱动 qdisc
QDISC_ENABLED=0

# 默认 system；dot 必须同时提供主机名
PRIVATE_DNS_MODE=system
PRIVATE_DNS_HOST=

# 默认 system；可选 auto5g / lte_auto
NETWORK_MODE=system
```

### 私人 DNS（DoT）

```sh
PRIVATE_DNS_MODE=dot
PRIVATE_DNS_HOST=one.one.one.one
```

这里使用的是 Android“私人 DNS”的 **DNS over TLS（DoT）**，不是 DoH；不要填 `https://...`、IP 或带路径的地址。主机名只是配置示例，模块没有默认强制任何 DNS 服务商。

首次接管前保存 `private_dns_mode` 和 `private_dns_specifier`，包括“原来不存在”的 `null` 状态。重复执行不会叠加备份。若用户或系统在接管后改成其他值，模块会保留新值；`reset` 也不会把外部新值误恢复成旧备份。

检测到活动 `tun*`、`ppp*` 或 `wg*` 接口时，模块暂不接管或释放 DNS。启用事件监听后，VPN 断开会触发一次延迟应用；没有 `ip monitor` 能力的系统可在 VPN 断开后手动执行 `apply`。

将 `PRIVATE_DNS_MODE` 改回 `system` 并执行 `apply`，会恢复本模块仍拥有的 DNS 设置；如果当前值已被外部修改，则保留当前值并释放所有权。

## 手动锁 LTE/NR 频段

`bandlock` 与 `NETWORK_MODE` 不同：后者只控制是否允许 NR 等网络制式，前者通过 MTK 工程模式使用的 `AT+EPBSEH` 接口限制具体 LTE/NR 频段。本版不锁 EARFCN/NRARFCN、PCI 或小区，也不发送 Qualcomm 命令。

先对目标 SIM 做只读探测：

```sh
su -c '/data/adb/modules/gt7_network/gt7-net.sh bandlock probe --sim 1'
```

`probe` 和 `status` 只发送 `AT`、`AT+EPBSEH=?` 与 `AT+EPBSEH?` 查询，输出通道、硬件声明支持的频段和当前频段，不执行锁频写入。SIM2 使用 `--sim 2`，不会退回 SIM1 通道。

确认输出可用后，例如只允许 LTE B1/B3/B8 和 NR n41/n78/n79：

```sh
su -c '/data/adb/modules/gt7_network/gt7-net.sh bandlock set --sim 1 --lte 1,3,8 --nr 41,78,79 --confirm'
```

可以只写 `--lte` 或 `--nr`，未指定的制式保持当前值。频段列表必须是逗号分隔的正整数，且每个频段都必须在 `Supported` 列表内。LTE 通过 EPBSEH 的三个 32 位字设置，因此本实现接受 B1-B96；NR 范围由手机返回的掩码长度决定。`all` 表示该制式恢复为硬件声明的全部频段，但不等于恢复用户锁定前的组合。

恢复本模块锁定前的确切 LTE/NR 组合：

```sh
su -c '/data/adb/modules/gt7_network/gt7-net.sh bandlock restore --sim 1 --confirm'
```

普通 `reset` 和卸载恢复也会处理仍由模块拥有的锁频状态。备份位于 `/data/adb/gt7_network/band-lock/`，写入前保存原值，写后读回不一致会尝试回滚；读取失败时保留备份，不会把读取失败误判为外部修改。如果用户或工程菜单后来改了频段，模块保留外部新值，不再强行覆盖。

错误锁频可能导致无服务，包括紧急呼叫受影响。必须逐项使用 `Supported` 中实际存在的频段，并确保知道恢复方法。该功能不随普通 `apply`、Action 或开机服务自动执行。与 `oplus-network-helper` 中的基带锁频一样，只要 GT7 基带本身保存 EPBSEH 配置，临时 Root 写入后重启也可以继续生效，不需要模块再次执行。重启后若仍有 Root，可用 `bandlock status` 读回核验；若 Root 已消失，已保存的基带设置仍可保持，但要重新取得 Root 或通过其他可用工程接口才能修改、恢复。

GT7 的 EPBSEH 支持尚未真机确认。若通道不存在、AT 超时、返回 `ERROR`、字段格式不明或读回不符，模块会拒绝或报告失败，不退回高通程序或厂商私有属性。接口语义调研参考 [bunnylock 的公开 MediaTek 实现](https://github.com/btsearch/bunnylock)，本模块为独立 shell 实现，不包含其 APK、源码或预编译程序。

### 网络制式

```sh
# 保留当前所有 RAT，只添加标准 NR 位
NETWORK_MODE=auto5g

# 保留当前所有非 NR RAT，只移除标准 NR 位
NETWORK_MODE=lte_auto
```

实现使用 Android 17 的：

```text
cmd phone get-active-sub-id-list
cmd phone get-allowed-network-types-for-users -s <subId>
cmd phone set-allowed-network-types-for-users -s <subId> -m <动态掩码>
```

模块逐张活动 SIM 读取当前掩码，只增删公开标准位 `NETWORK_TYPE_BITMASK_NR (1 << 19)`。`lte_auto` 不是“纯 4G”：LTE、3G、2G 等原有位都会保留。没有 `4g_only` 模式，也不写 `preferred_network_mode*`、固定 33/11/9 掩码或 `oplus.radio.smart5g_*`。

如果活动 subId 列表、当前掩码或写后读回不符合纯数字或明确的 AOSP 标签格式，该项会报错并停止修改对应设置，不回退到风险更高的私有接口。开机服务只针对 Telephony 初始化做最多三次、每次间隔五秒的有限重试，不是常驻轮询。`auto5g` 只解除本模块管理的用户侧 NR 限制，不保证弱覆盖、运营商或基站不支持时一定显示/连接 5G。

### qdisc 与事件监听

`QDISC_ENABLED=1` 后，只处理处于 UP 状态的 GT7 Wi-Fi/联发科数据网卡：`wlan*`、`swlan*`、`ccmni*`、`v4-ccmni*`。逐个实测 `fq_codel`，不支持时再试 `fq`。

- 已经是 `fq_codel`、`fq` 或 `cake` 时保持原状。
- `noqueue`、未知队列和 `mq` 多队列网卡保持原状，不覆盖根队列或子队列。
- 原根队列类型保存到外置状态目录，`reset` 可尝试恢复；运行时队列在重启后也会由内核重建。
- 不建立定时轮询。`watch.sh` 只订阅 `ip monitor link address` 事件，网络/VPN 接口变化时仅重试 qdisc 和 DNS，不在每次事件中重复改写网络制式。

## 恢复与卸载

手动恢复本模块仍拥有的全部原值：

```sh
su -c '/data/adb/modules/gt7_network/gt7-net.sh reset'
```

`reset` 会停止事件监听，恢复运行时内核参数、私人 DNS、网络制式和可恢复的 qdisc。配置默认保留，便于之后重新应用。即使配置存在未知键或非法值，也仍然可以执行 `reset`。

从 Root 管理器卸载模块时会调用 `uninstall.sh` 执行同一恢复流程，并在全部成功后删除 `/data/adb/gt7_network`。若某项恢复失败，状态目录会保留以便排查和重试。若 SIM 当前不活动、VPN 正在运行或系统接口暂时不可用，先解决对应条件再执行 `reset`；不要在恢复失败后直接删除备份目录。

外部程序后来修改的值不属于模块，模块会有意保留。运行时 sysctl/qdisc 无论如何都不能跨完整重启永久保存，这与其是否备份无关。

## 本地构建与测试

在本目录运行：

```powershell
.\Build-Module.ps1
.\Test-Package.ps1
```

ZIP 输出到项目 `dist\GT7-Network-v1.1.0.zip`，同时生成 SHA-256。构建器使用固定文件清单，只打包模块运行所需文件，不把测试工具、临时目录或电脑配置带入 ZIP，并统一使用 LF 和 UTF-8 无 BOM。

有 bash、Android mksh 或 BusyBox ash 时可运行：

```sh
sh tests/mock-test.sh
```

测试把 `/proc`、`/sys`、状态目录和 `settings`/`cmd phone`/`tc` 全部替换为本地模拟，不需要 Root、ADB 或手机。覆盖安全门、备份恢复、幂等、VPN、外部修改、NR 位运算和 mq 保留。

## 验证范围

该版本已通过本地 ZIP 包结构、保守默认值和危险操作静态检查。当前 Windows 构建环境没有可用的 POSIX shell，因此随附的 `tests/mock-test.sh` 尚未实际执行，也未在 GT7 真机 Root 环境验证。ColorOS 17 的 `cmd phone` 输出若与可识别格式不同，模块会拒绝修改并记录诊断，而不是猜测参数。首次真机使用建议先保持 DNS、网络制式、qdisc 为默认值，确认开机服务和日志正常后，再逐项开启并做单变量对照。

本模块不承诺网速翻倍、降低延迟、增强信号、突破运营商限速或改善续航。BBR、缓冲和队列调度可能改变不同负载下的吞吐/时延表现，应通过实际网络环境测试决定是否保留。
