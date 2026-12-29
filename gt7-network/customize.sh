#!/system/bin/sh

ui_print "- 校验真我 GT7 / Android 17 / ColorOS 17"

gt7_model=$(getprop ro.product.model)
gt7_release=$(getprop ro.build.version.release)
gt7_oplus=$(getprop ro.build.version.oplusrom)

if [ "$gt7_model" != "RMX6688" ]; then
  abort "仅支持 RMX6688；当前型号：${gt7_model:-未知}"
fi
if [ "$gt7_release" != "17" ]; then
  abort "仅支持 Android 17；当前版本：${gt7_release:-未知}"
fi
case "$gt7_oplus" in
  V17*|17*) ;;
  *) abort "仅支持 ColorOS/OPlus 17；当前版本：${gt7_oplus:-未知}" ;;
esac

if [ -L /data/adb/gt7_network ]; then
  abort "状态目录不能是符号链接：/data/adb/gt7_network"
fi
mkdir -p /data/adb/gt7_network || abort "无法创建状态目录"
chmod 0700 /data/adb/gt7_network
if [ ! -f /data/adb/gt7_network/config.conf ]; then
  cp "$MODPATH/config.conf" /data/adb/gt7_network/config.conf || abort "无法写入默认配置"
fi
chmod 0600 /data/adb/gt7_network/config.conf

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/gt7-net.sh" 0 0 0755
set_perm "$MODPATH/common.sh" 0 0 0755
set_perm "$MODPATH/sysctl.sh" 0 0 0755
set_perm "$MODPATH/dns.sh" 0 0 0755
set_perm "$MODPATH/network-mode.sh" 0 0 0755
set_perm "$MODPATH/qdisc.sh" 0 0 0755
set_perm "$MODPATH/band-lock.sh" 0 0 0755
set_perm "$MODPATH/watch.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755

ui_print "- GT7 Network v1.1.0 安装完成"
ui_print "- 配置：/data/adb/gt7_network/config.conf"
ui_print "- 默认不接管私人 DNS 或网络制式"
ui_print "- 临时 Root 重启失效后，开机脚本也无法执行"
