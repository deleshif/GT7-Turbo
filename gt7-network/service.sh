#!/system/bin/sh

MODDIR=$(CDPATH= cd "$(dirname "$0")" && pwd)
export GT7_NET_MODULE_DIR="$MODDIR"

# late_start 后等待系统启动完成。等待只发生在开机阶段，不是常驻轮询。
gt7_wait=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$gt7_wait" -lt 120 ]; do
  sleep 2
  gt7_wait=$((gt7_wait + 2))
done

[ "$(getprop sys.boot_completed)" = "1" ] || exit 1
mkdir -p /data/adb/gt7_network || exit 1
"$MODDIR/gt7-net.sh" apply --start-watch --boot >/data/adb/gt7_network/boot.log 2>&1
