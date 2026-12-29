#!/system/bin/sh

sysctl_key() {
  printf '%s' "${1#/}" | tr '/.' '__'
}

sysctl_read() {
  sr_value=$(cat "$1" 2>/dev/null) || return 1
  normalize_scalar "$sr_value"
}

sysctl_restore_one() {
  ro_path=$1
  ro_base="$STATE_DIR/sysctl/$(sysctl_key "$ro_path")"
  [ -f "$ro_base.original" ] || return 0
  ro_original=$(cat "$ro_base.original" 2>/dev/null)
  ro_expected=$(cat "$ro_base.expected" 2>/dev/null)
  if [ ! -e "$ro_path" ]; then
    rm -f "$ro_base.original" "$ro_base.expected" "$ro_base.path"
    return 0
  fi
  ro_current=$(sysctl_read "$ro_path" 2>/dev/null)
  if [ -z "$ro_current" ]; then
    fail "无法读取 $ro_path 当前值；备份已保留"
    return 1
  fi
  if [ "$ro_current" = "$ro_original" ]; then
    rm -f "$ro_base.original" "$ro_base.expected" "$ro_base.path"
    return 0
  fi
  if [ -z "$ro_expected" ] || [ "$ro_current" != "$ro_expected" ]; then
    report "保留已被其他组件修改的内核参数：$ro_path"
    rm -f "$ro_base.original" "$ro_base.expected" "$ro_base.path"
    return 0
  fi
  if ! printf '%s\n' "$ro_original" >"$ro_path" 2>/dev/null; then
    fail "无法恢复 $ro_path"
    return 1
  fi
  ro_after=$(sysctl_read "$ro_path" 2>/dev/null)
  if [ "$ro_after" != "$ro_original" ]; then
    fail "恢复后读回不一致：$ro_path"
    return 1
  fi
  rm -f "$ro_base.original" "$ro_base.expected" "$ro_base.path"
  log_msg "已恢复 $ro_path"
  return 0
}

sysctl_owned_write() {
  ow_path=$1
  ow_want=$(normalize_scalar "$2")
  case "$ow_path" in
    "$PROC_SYS_ROOT"/net/*) ;;
    *) fail "拒绝管理白名单外路径：$ow_path"; return 1 ;;
  esac
  [ -w "$ow_path" ] || return 0
  ow_current=$(sysctl_read "$ow_path" 2>/dev/null) || return 0
  ow_base="$STATE_DIR/sysctl/$(sysctl_key "$ow_path")"

  if [ -f "$ow_base.original" ]; then
    ow_original=$(cat "$ow_base.original" 2>/dev/null)
    ow_expected=$(cat "$ow_base.expected" 2>/dev/null)
    if [ -n "$ow_expected" ] && [ "$ow_current" != "$ow_expected" ] && [ "$ow_current" != "$ow_original" ]; then
      report "跳过外部已修改的内核参数：$ow_path"
      return 0
    fi
  else
    [ "$ow_current" = "$ow_want" ] && return 0
    printf '%s\n' "$ow_current" >"$ow_base.original" || { fail "无法备份 $ow_path"; return 1; }
    printf '%s\n' "$ow_path" >"$ow_base.path"
  fi

  [ "$ow_current" = "$ow_want" ] && return 0
  if ! printf '%s\n' "$ow_want" >"$ow_path" 2>/dev/null; then
    fail "写入失败：$ow_path"
    return 1
  fi
  ow_after=$(sysctl_read "$ow_path" 2>/dev/null)
  if [ "$ow_after" != "$ow_want" ]; then
    fail "写入后读回不一致：$ow_path"
    return 1
  fi
  printf '%s\n' "$ow_after" >"$ow_base.expected"
  log_msg "$ow_path: $ow_current -> $ow_after"
  return 0
}

sysctl_write_min() {
  wm_path=$1
  wm_want=$2
  wm_cur=$(sysctl_read "$wm_path" 2>/dev/null) || return 0
  case "$wm_cur$wm_want" in ''|*[!0-9]*) return 0 ;; esac
  if [ "$wm_cur" -lt "$wm_want" ] 2>/dev/null; then
    sysctl_owned_write "$wm_path" "$wm_want"
  fi
}

sysctl_triplet_raise() {
  tr_path=$1
  tr_target_def=$2
  tr_target_max=$3
  tr_cur=$(sysctl_read "$tr_path" 2>/dev/null) || return 0
  set -- $tr_cur
  [ "$#" -eq 3 ] || return 0
  case "$1$2$3" in ''|*[!0-9]*) return 0 ;; esac
  tr_min=$1
  tr_def=$2
  tr_max=$3
  [ "$tr_def" -lt "$tr_target_def" ] 2>/dev/null && tr_def=$tr_target_def
  [ "$tr_max" -lt "$tr_target_max" ] 2>/dev/null && tr_max=$tr_target_max
  [ "$tr_def" -gt "$tr_max" ] 2>/dev/null && tr_def=$tr_max
  [ "$tr_min" -gt "$tr_def" ] 2>/dev/null && tr_min=$tr_def
  sysctl_owned_write "$tr_path" "$tr_min $tr_def $tr_max"
}

restore_buffers() {
  for rb_name in core/rmem_max core/wmem_max core/netdev_max_backlog \
    ipv4/tcp_rmem ipv4/tcp_wmem ipv4/udp_rmem_min ipv4/udp_wmem_min; do
    sysctl_restore_one "$PROC_SYS_ROOT/net/$rb_name" || true
  done
}

apply_sysctl() {
  if [ "$SYSCTL_ENABLED" != "1" ]; then
    restore_sysctls
    return
  fi

  if [ "$BBR_ENABLED" = "1" ]; then
    sc_avail=$(cat "$PROC_SYS_ROOT/net/ipv4/tcp_available_congestion_control" 2>/dev/null)
    case " $sc_avail " in
      *" bbr "*) sysctl_owned_write "$PROC_SYS_ROOT/net/ipv4/tcp_congestion_control" bbr || true ;;
      *) log_msg "内核未提供 BBR，跳过" ;;
    esac
  else
    sysctl_restore_one "$PROC_SYS_ROOT/net/ipv4/tcp_congestion_control" || true
  fi

  if [ "$TCP_FASTOPEN_ENABLED" = "1" ]; then
    sc_tfo=$(sysctl_read "$PROC_SYS_ROOT/net/ipv4/tcp_fastopen" 2>/dev/null)
    case "$sc_tfo" in
      ''|*[!0-9]*) ;;
      *) if [ "$((sc_tfo & 1))" = "0" ]; then
           sysctl_owned_write "$PROC_SYS_ROOT/net/ipv4/tcp_fastopen" "$((sc_tfo | 1))" || true
         fi ;;
    esac
  else
    sysctl_restore_one "$PROC_SYS_ROOT/net/ipv4/tcp_fastopen" || true
  fi

  if [ "$KEEP_CWND_ENABLED" = "1" ]; then
    sysctl_owned_write "$PROC_SYS_ROOT/net/ipv4/tcp_slow_start_after_idle" 0 || true
  else
    sysctl_restore_one "$PROC_SYS_ROOT/net/ipv4/tcp_slow_start_after_idle" || true
  fi

  if [ "$BUFFER_TUNE_ENABLED" = "1" ]; then
    # GT7 大内存机型专用上限；已有更高值一律保留。
    sysctl_write_min "$PROC_SYS_ROOT/net/core/rmem_max" 16777216 || true
    sysctl_write_min "$PROC_SYS_ROOT/net/core/wmem_max" 16777216 || true
    sysctl_triplet_raise "$PROC_SYS_ROOT/net/ipv4/tcp_rmem" 131072 16777216 || true
    sysctl_triplet_raise "$PROC_SYS_ROOT/net/ipv4/tcp_wmem" 65536 8388608 || true
    sysctl_write_min "$PROC_SYS_ROOT/net/ipv4/udp_rmem_min" 16384 || true
    sysctl_write_min "$PROC_SYS_ROOT/net/ipv4/udp_wmem_min" 16384 || true
    sysctl_write_min "$PROC_SYS_ROOT/net/core/netdev_max_backlog" 4096 || true
  else
    restore_buffers
  fi
}

restore_sysctls() {
  for rs_original in "$STATE_DIR"/sysctl/*.original; do
    [ -f "$rs_original" ] || continue
    rs_base=${rs_original%.original}
    [ -f "$rs_base.path" ] || continue
    rs_path=$(cat "$rs_base.path" 2>/dev/null)
    case "$rs_path" in
      "$PROC_SYS_ROOT"/net/*) sysctl_restore_one "$rs_path" || true ;;
      *) report "忽略非法恢复路径：$rs_path" ;;
    esac
  done
}
