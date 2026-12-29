#!/system/bin/sh

MODDIR=$(CDPATH= cd "$(dirname "$0")" && pwd)
export GT7_NET_MODULE_DIR="$MODDIR"
"$MODDIR/gt7-net.sh" reset --uninstall
