#!/system/bin/sh

MODDIR=${GT7_NET_MODULE_DIR:-$(CDPATH= cd "$(dirname "$0")" && pwd)}
STATE_DIR=${GT7_NET_STATE_DIR:-/data/adb/gt7_network}
RUNTIME_DIR=${GT7_NET_RUNTIME_DIR:-/dev}
WATCH_FIFO="$RUNTIME_DIR/gt7-network.watch.fifo"
WATCH_IP_PID=

watch_cleanup() {
  [ -n "$WATCH_IP_PID" ] && kill "$WATCH_IP_PID" 2>/dev/null || true
  rm -f "$WATCH_FIFO"
}
trap watch_cleanup EXIT HUP INT TERM

rm -f "$WATCH_FIFO"
mkfifo "$WATCH_FIFO" || exit 1
ip monitor link address >"$WATCH_FIFO" 2>/dev/null &
WATCH_IP_PID=$!

while IFS= read -r watch_line; do
  case "$watch_line" in
    *wlan[0-9]*|*swlan[0-9]*|*ccmni[0-9]*|*v4-ccmni[0-9]*|*tun[0-9]*|*ppp[0-9]*|*wg[0-9]*)
      # 串行读取自然合并同一批事件；只响应内核事件，不建立定时轮询。
      sleep 1
      "$MODDIR/gt7-net.sh" apply --event >/dev/null 2>&1
      ;;
  esac
done <"$WATCH_FIFO"
