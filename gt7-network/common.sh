#!/system/bin/sh

MODDIR=${GT7_NET_MODULE_DIR:-$(CDPATH= cd "$(dirname "$0")" && pwd)}
STATE_DIR=${GT7_NET_STATE_DIR:-/data/adb/gt7_network}
PROC_SYS_ROOT=${GT7_NET_PROC_SYS_ROOT:-/proc/sys}
SYS_CLASS_NET=${GT7_NET_SYS_CLASS_NET:-/sys/class/net}
RUNTIME_DIR=${GT7_NET_RUNTIME_DIR:-/dev}
CONFIG_FILE="$STATE_DIR/config.conf"
LOG_FILE="$STATE_DIR/gt7-network.log"
WATCH_PID_FILE="$RUNTIME_DIR/gt7-network.watch.pid"
DNS_STATE_FILE="$STATE_DIR/private-dns.state"
GT7_FAILURES=0
GT7_QUIET=0
export GT7_NET_STATE_DIR="$STATE_DIR" GT7_NET_PROC_SYS_ROOT="$PROC_SYS_ROOT"
export GT7_NET_SYS_CLASS_NET="$SYS_CLASS_NET" GT7_NET_RUNTIME_DIR="$RUNTIME_DIR"

ensure_layout() {
  if [ -L "$STATE_DIR" ]; then
    echo "状态目录不能是符号链接：$STATE_DIR" >&2
    return 1
  fi
  [ -d "$RUNTIME_DIR" ] || mkdir -p "$RUNTIME_DIR" || return 1
  mkdir -p "$STATE_DIR/sysctl" "$STATE_DIR/network-mode" "$STATE_DIR/qdisc" || return 1
  chmod 0700 "$STATE_DIR" 2>/dev/null || true
  if [ ! -f "$CONFIG_FILE" ]; then
    cp "$MODDIR/config.conf" "$CONFIG_FILE" || return 1
  fi
  chmod 0600 "$CONFIG_FILE" 2>/dev/null || true
  return 0
}

log_msg() {
  [ -d "$STATE_DIR" ] || return 0
  if [ -f "$LOG_FILE" ]; then
    log_size=$(wc -c <"$LOG_FILE" 2>/dev/null)
    case "$log_size" in
      ''|*[!0-9]*) ;;
      *) if [ "$log_size" -gt 262144 ]; then
           tail -n 200 "$LOG_FILE" 2>/dev/null >"$LOG_FILE.tmp" && mv "$LOG_FILE.tmp" "$LOG_FILE"
         fi ;;
    esac
  fi
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$*" >>"$LOG_FILE" 2>/dev/null || true
}

report() {
  [ "$GT7_QUIET" = "1" ] || printf '%s\n' "$*"
  log_msg "$*"
}

fail() {
  report "错误：$*"
  GT7_FAILURES=$((GT7_FAILURES + 1))
}

load_config() {
  SYSCTL_ENABLED=1
  BBR_ENABLED=1
  TCP_FASTOPEN_ENABLED=1
  KEEP_CWND_ENABLED=1
  BUFFER_TUNE_ENABLED=1
  QDISC_ENABLED=0
  PRIVATE_DNS_MODE=system
  PRIVATE_DNS_HOST=
  NETWORK_MODE=system

  [ -f "$CONFIG_FILE" ] || { echo "缺少配置：$CONFIG_FILE" >&2; return 1; }
  while IFS='=' read -r cfg_key cfg_value; do
    cfg_key=${cfg_key%$(printf '\r')}
    cfg_value=${cfg_value%$(printf '\r')}
    case "$cfg_key" in
      ''|'#'*) continue ;;
      SYSCTL_ENABLED) SYSCTL_ENABLED=$cfg_value ;;
      BBR_ENABLED) BBR_ENABLED=$cfg_value ;;
      TCP_FASTOPEN_ENABLED) TCP_FASTOPEN_ENABLED=$cfg_value ;;
      KEEP_CWND_ENABLED) KEEP_CWND_ENABLED=$cfg_value ;;
      BUFFER_TUNE_ENABLED) BUFFER_TUNE_ENABLED=$cfg_value ;;
      QDISC_ENABLED) QDISC_ENABLED=$cfg_value ;;
      PRIVATE_DNS_MODE) PRIVATE_DNS_MODE=$cfg_value ;;
      PRIVATE_DNS_HOST) PRIVATE_DNS_HOST=$cfg_value ;;
      NETWORK_MODE) NETWORK_MODE=$cfg_value ;;
      *) echo "配置包含未知键：$cfg_key" >&2; return 1 ;;
    esac
  done <"$CONFIG_FILE"

  for cfg_pair in "SYSCTL_ENABLED=$SYSCTL_ENABLED" "BBR_ENABLED=$BBR_ENABLED" \
    "TCP_FASTOPEN_ENABLED=$TCP_FASTOPEN_ENABLED" "KEEP_CWND_ENABLED=$KEEP_CWND_ENABLED" \
    "BUFFER_TUNE_ENABLED=$BUFFER_TUNE_ENABLED" "QDISC_ENABLED=$QDISC_ENABLED"; do
    case "$cfg_pair" in
      *=0|*=1) ;;
      *) echo "布尔配置只能为 0 或 1：$cfg_pair" >&2; return 1 ;;
    esac
  done
  case "$PRIVATE_DNS_MODE" in
    system|dot) ;;
    *) echo "PRIVATE_DNS_MODE 只能为 system 或 dot" >&2; return 1 ;;
  esac
  case "$NETWORK_MODE" in
    system|auto5g|lte_auto) ;;
    *) echo "NETWORK_MODE 只能为 system、auto5g 或 lte_auto" >&2; return 1 ;;
  esac
  if [ "$PRIVATE_DNS_MODE" = "dot" ] && ! valid_dns_host "$PRIVATE_DNS_HOST"; then
    echo "dot 模式需要合法 DNS 主机名（不是 IP、URL 或 DoH 地址）" >&2
    return 1
  fi
  return 0
}

valid_dns_host() {
  vdh_host=$1
  [ "${#vdh_host}" -le 253 ] || return 1
  case "$vdh_host" in
    ''|*[!A-Za-z0-9.-]*|.*|*.|-*|*-|*..*|*.-*|*-.*) return 1 ;;
  esac
  case "$vdh_host" in
    *[!0-9.]*) return 0 ;;
    *) return 1 ;;
  esac
}

require_root() {
  if [ "$(id -u 2>/dev/null)" != "0" ]; then
    echo "需要 Root；请从 APatch/Magisk 执行，不要直接用普通 ADB shell 应用。" >&2
    return 1
  fi
  return 0
}

device_supported() {
  [ "$(getprop ro.product.model)" = "RMX6688" ] || return 1
  [ "$(getprop ro.build.version.release)" = "17" ] || return 1
  case "$(getprop ro.build.version.oplusrom)" in
    V17*|17*) return 0 ;;
    *) return 1 ;;
  esac
}

normalize_scalar() {
  set -- $1
  printf '%s' "$*"
}

vpn_active() {
  for vpn_dev in "$SYS_CLASS_NET"/tun[0-9]* "$SYS_CLASS_NET"/ppp[0-9]* "$SYS_CLASS_NET"/wg[0-9]*; do
    [ -e "$vpn_dev" ] || continue
    vpn_flags=$(cat "$vpn_dev/flags" 2>/dev/null)
    case "$vpn_flags" in
      0x*|[0-9]*) [ "$((vpn_flags & 1))" = "1" ] 2>/dev/null && return 0 ;;
    esac
  done
  return 1
}

acquire_lock() {
  APPLY_LOCK="$RUNTIME_DIR/gt7-network.apply.lock"
  if ! mkdir "$APPLY_LOCK" 2>/dev/null; then
    if [ -f "$APPLY_LOCK/pid" ]; then
      lock_pid=$(cat "$APPLY_LOCK/pid" 2>/dev/null)
      case "$lock_pid" in
        ''|*[!0-9]*) ;;
        *) if kill -0 "$lock_pid" 2>/dev/null; then
             log_msg "已有 apply 正在运行，PID=$lock_pid"
             return 2
           fi ;;
      esac
    fi
    [ -L "$APPLY_LOCK" ] && return 1
    rm -rf "$APPLY_LOCK"
    mkdir "$APPLY_LOCK" 2>/dev/null || return 1
  fi
  printf '%s\n' "$$" >"$APPLY_LOCK/pid"
  trap 'rm -rf "$APPLY_LOCK"' EXIT HUP INT TERM
  return 0
}

watch_pid_alive() {
  wp_pid=$1
  case "$wp_pid" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$wp_pid" 2>/dev/null || return 1
  [ -r "/proc/$wp_pid/cmdline" ] || return 1
  wp_cmd=$(tr '\000' ' ' <"/proc/$wp_pid/cmdline" 2>/dev/null)
  case "$wp_cmd" in
    *gt7_network/watch.sh*|*gt7-network/watch.sh*) return 0 ;;
    *) return 1 ;;
  esac
}

stop_watch() {
  [ -f "$WATCH_PID_FILE" ] || return 0
  sw_pid=$(cat "$WATCH_PID_FILE" 2>/dev/null)
  if watch_pid_alive "$sw_pid"; then kill "$sw_pid" 2>/dev/null || true; fi
  rm -f "$WATCH_PID_FILE" "$RUNTIME_DIR/gt7-network.watch.fifo"
}

start_watch() {
  sw_needed=0
  [ "$QDISC_ENABLED" = "1" ] && sw_needed=1
  [ "$PRIVATE_DNS_MODE" = "dot" ] && sw_needed=1
  [ -f "$DNS_STATE_FILE" ] && sw_needed=1
  [ "$sw_needed" = "1" ] || { stop_watch; return 0; }

  if [ -f "$WATCH_PID_FILE" ]; then
    sw_old=$(cat "$WATCH_PID_FILE" 2>/dev/null)
    if watch_pid_alive "$sw_old"; then return 0; fi
    rm -f "$WATCH_PID_FILE"
  fi
  command -v ip >/dev/null 2>&1 || { report "跳过事件监听：系统没有 ip 命令"; return 0; }
  "$MODDIR/watch.sh" >/dev/null 2>&1 &
  sw_pid=$!
  printf '%s\n' "$sw_pid" >"$WATCH_PID_FILE"
  log_msg "事件监听已启动，PID=$sw_pid"
}
