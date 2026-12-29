#!/system/bin/sh

MODDIR=${GT7_NET_MODULE_DIR:-$(CDPATH= cd "$(dirname "$0")" && pwd)}
export GT7_NET_MODULE_DIR="$MODDIR"
. "$MODDIR/common.sh"
. "$MODDIR/sysctl.sh"
. "$MODDIR/dns.sh"
. "$MODDIR/network-mode.sh"
. "$MODDIR/qdisc.sh"
. "$MODDIR/band-lock.sh"

usage() {
  cat <<'EOF_USAGE'
GT7 Network v1.1.0
用法：gt7-net.sh <命令> [选项]
  apply [--start-watch]  校验配置并应用全部功能
  status                显示当前状态，不修改手机设置
  diagnose              状态、内核能力和最近日志
  reset [--uninstall]   停止监听并恢复本模块仍拥有的原值
  bandlock ...          MTK 锁 LTE/NR 频段（probe/set/restore）
  help                  显示帮助
配置：/data/adb/gt7_network/config.conf
EOF_USAGE
}

show_status() {
  printf 'GT7 Network v1.1.0 | model=%s Android=%s ColorOS=%s\n' \
    "$(getprop ro.product.model)" "$(getprop ro.build.version.release)" \
    "$(getprop ro.build.version.oplusrom)"
  printf 'Config: %s\n' "$CONFIG_FILE"
  printf 'Features: sysctl=%s bbr=%s tfo=%s keep_cwnd=%s buffers=%s qdisc=%s dns=%s rat=%s\n' \
    "$SYSCTL_ENABLED" "$BBR_ENABLED" "$TCP_FASTOPEN_ENABLED" "$KEEP_CWND_ENABLED" \
    "$BUFFER_TUNE_ENABLED" "$QDISC_ENABLED" "$PRIVATE_DNS_MODE" "$NETWORK_MODE"
  printf 'TCP: congestion=%s available=%s fastopen=%s slow_start_after_idle=%s\n' \
    "$(sysctl_read "$PROC_SYS_ROOT/net/ipv4/tcp_congestion_control" 2>/dev/null)" \
    "$(sysctl_read "$PROC_SYS_ROOT/net/ipv4/tcp_available_congestion_control" 2>/dev/null)" \
    "$(sysctl_read "$PROC_SYS_ROOT/net/ipv4/tcp_fastopen" 2>/dev/null)" \
    "$(sysctl_read "$PROC_SYS_ROOT/net/ipv4/tcp_slow_start_after_idle" 2>/dev/null)"
  dns_status
  network_mode_status
  qdisc_status
  sw_state=stopped
  if [ -f "$WATCH_PID_FILE" ]; then
    sw_pid=$(cat "$WATCH_PID_FILE" 2>/dev/null)
    case "$sw_pid" in
      ''|*[!0-9]*) ;;
      *) watch_pid_alive "$sw_pid" && sw_state="running:$sw_pid" ;;
    esac
  fi
  printf 'Watcher: %s\nState: %s\n' "$sw_state" "$STATE_DIR"
}

COMMAND=${1:-help}
[ "$#" -gt 0 ] && shift
START_WATCH=0
EVENT_ONLY=0
UNINSTALL=0
BOOT_MODE=0

if [ "$COMMAND" = "bandlock" ]; then
  case "$STATE_DIR" in
    ''|/|/data|/data/adb) echo "非法状态目录：$STATE_DIR" >&2; exit 1 ;;
  esac
  ensure_layout || { echo "无法初始化 $STATE_DIR" >&2; exit 1; }
  require_root || exit 1
  if [ "${1:-}" != "restore" ] && ! device_supported; then
    echo "拒绝锁频：仅支持 RMX6688 + Android/OPlus 17" >&2
    exit 1
  fi
  acquire_lock || { echo "另一个操作正在运行或锁目录异常" >&2; exit 1; }
  bl_cli "$@"
  exit $?
fi

for arg in "$@"; do
  case "$arg" in
    --start-watch) START_WATCH=1 ;;
    --event) EVENT_ONLY=1 ;;
    --boot) BOOT_MODE=1 ;;
    --uninstall) UNINSTALL=1 ;;
    *) echo "未知选项：$arg" >&2; usage; exit 2 ;;
  esac
done

case "$STATE_DIR" in
  ''|/|/data|/data/adb) echo "非法状态目录：$STATE_DIR" >&2; exit 1 ;;
esac
ensure_layout || { echo "无法初始化 $STATE_DIR" >&2; exit 1; }

case "$COMMAND" in
  apply)
    load_config || exit 2
    require_root || exit 1
    if ! device_supported; then
      echo "拒绝应用：仅支持 RMX6688 + Android/OPlus 17" >&2
      exit 1
    fi
    acquire_lock
    lock_rc=$?
    if [ "$lock_rc" != "0" ]; then
      [ "$EVENT_ONLY" = "1" ] && exit 0
      echo "另一个 apply 正在运行或锁目录异常" >&2
      exit 1
    fi
    if [ "$EVENT_ONLY" = "1" ]; then
      apply_qdisc
      apply_dns
    else
      apply_sysctl
      apply_dns
      apply_network_mode
      apply_qdisc
    fi
    if [ "$START_WATCH" = "1" ]; then start_watch; fi
    if [ "$GT7_FAILURES" = "0" ]; then
      report "应用完成"
      exit 0
    fi
    report "应用完成，但有 $GT7_FAILURES 项需要检查"
    exit 1
    ;;
  status)
    load_config || exit 2
    show_status
    ;;
  diagnose)
    load_config || exit 2
    show_status
    printf '\n--- 最近日志 ---\n'
    [ -f "$LOG_FILE" ] && tail -n 60 "$LOG_FILE" 2>/dev/null
    ;;
  reset)
    require_root || exit 1
    acquire_lock || { echo "另一个 apply 正在运行或锁目录异常" >&2; exit 1; }
    stop_watch
    restore_sysctls
    release_dns 1
    restore_network_modes
    restore_qdisc
    restore_band_locks
    if [ "$UNINSTALL" = "1" ] && [ "$GT7_FAILURES" = "0" ]; then
      if [ "$STATE_DIR" != "/data/adb/gt7_network" ]; then
        report "非标准状态目录，保留而不递归删除：$STATE_DIR"
        trap - EXIT HUP INT TERM
        rm -rf "$APPLY_LOCK"
        exit 0
      fi
      trap - EXIT HUP INT TERM
      rm -rf "$APPLY_LOCK"
      rm -rf "$STATE_DIR"
    elif [ "$GT7_FAILURES" = "0" ]; then
      report "恢复完成；配置仍保留在 $CONFIG_FILE"
      exit 0
    else
      report "恢复未全部完成：$GT7_FAILURES 项失败，相关备份已保留"
      exit 1
    fi
    ;;
  help|-h|--help)
    usage
    ;;
  *)
    echo "未知命令：$COMMAND" >&2
    usage
    exit 2
    ;;
esac
