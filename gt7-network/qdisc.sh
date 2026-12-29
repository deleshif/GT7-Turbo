#!/system/bin/sh

is_gt7_netdev() {
  case "$1" in
    wlan[0-9]*|swlan[0-9]*|ccmni[0-9]*|v4-ccmni[0-9]*) return 0 ;;
    *) return 1 ;;
  esac
}

netdev_up() {
  nu_flags=$(cat "$SYS_CLASS_NET/$1/flags" 2>/dev/null) || return 1
  [ "$((nu_flags & 1))" = "1" ] 2>/dev/null
}

qdisc_root_type() {
  qr_dev=$1
  qr_show=$(tc qdisc show dev "$qr_dev" 2>/dev/null) || return 1
  while IFS= read -r qr_line; do
    case "$qr_line" in
      "qdisc "*" root"|"qdisc "*" root "*)
        set -- $qr_line
        printf '%s\n' "$2"
        return 0
        ;;
    esac
  done <<EOF_QDISC
$qr_show
EOF_QDISC
  return 1
}

qdisc_load_state() {
  QD_ORIGINAL=
  QD_EXPECTED=
  QD_VERSION=
  while IFS='=' read -r qd_key qd_value; do
    case "$qd_key" in
      version) QD_VERSION=$qd_value ;;
      original) QD_ORIGINAL=$qd_value ;;
      expected) QD_EXPECTED=$qd_value ;;
    esac
  done <"$1"
  [ "$QD_VERSION" = "1" ] || return 1
  case "$QD_ORIGINAL" in pfifo_fast|pfifo|bfifo|sfq) ;; *) return 1 ;; esac
  case "$QD_EXPECTED" in fq_codel|fq) ;; *) return 1 ;; esac
  return 0
}

qdisc_save_state() {
  qs_file=$1
  qs_tmp="$qs_file.tmp"
  {
    printf 'version=1\noriginal=%s\nexpected=%s\n' "$QD_ORIGINAL" "$QD_EXPECTED"
  } >"$qs_tmp" || return 1
  chmod 0600 "$qs_tmp" 2>/dev/null || true
  mv "$qs_tmp" "$qs_file"
}

qdisc_apply_dev() {
  qa_dev=$1
  qa_current=$(qdisc_root_type "$qa_dev")
  case "$qa_current" in
    ''|noqueue|mq)
      # 不覆盖 mq 根队列，也不逐个改写子队列。
      return 0
      ;;
    fq_codel|fq|cake) return 0 ;;
    pfifo_fast|pfifo|bfifo|sfq) ;;
    *) log_msg "$qa_dev 根队列 $qa_current 不在白名单，跳过"; return 0 ;;
  esac

  qa_state="$STATE_DIR/qdisc/$qa_dev.state"
  qa_had_state=0
  if [ -f "$qa_state" ]; then
    qdisc_load_state "$qa_state" || { fail "$qa_dev 队列备份损坏，未修改"; return; }
    qa_had_state=1
    if [ "$qa_current" != "$QD_ORIGINAL" ] && [ "$qa_current" != "$QD_EXPECTED" ]; then
      report "$qa_dev 队列已被外部修改，保留新值"
      return 0
    fi
  else
    QD_ORIGINAL=$qa_current
    QD_EXPECTED=
  fi

  for qa_candidate in fq_codel fq; do
    [ "$qa_current" = "$qa_candidate" ] && return 0
    QD_EXPECTED=$qa_candidate
    if ! qdisc_save_state "$qa_state"; then
      fail "无法保存 $qa_dev 队列备份"
      return
    fi
    if tc qdisc replace dev "$qa_dev" root "$qa_candidate" 2>/dev/null && \
      [ "$(qdisc_root_type "$qa_dev")" = "$qa_candidate" ]; then
      log_msg "$qa_dev 队列：$qa_current -> $qa_candidate（已备份 $QD_ORIGINAL）"
      return 0
    fi
  done
  if [ "$qa_had_state" = "0" ] && [ "$(qdisc_root_type "$qa_dev")" = "$QD_ORIGINAL" ]; then
    rm -f "$qa_state"
  fi
  log_msg "$qa_dev 不支持 fq_codel/fq，保持现有队列"
  return 0
}

qdisc_restore_dev() {
  qr_dev=$1
  case "$qr_dev" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac
  is_gt7_netdev "$qr_dev" || return 1
  qr_state="$STATE_DIR/qdisc/$qr_dev.state"
  [ -f "$qr_state" ] || return 0
  if [ ! -e "$SYS_CLASS_NET/$qr_dev" ]; then
    rm -f "$qr_state"
    return 0
  fi
  qdisc_load_state "$qr_state" || { fail "$qr_dev 队列备份损坏，请重启恢复运行时队列"; return; }
  qr_current=$(qdisc_root_type "$qr_dev")
  if [ -z "$qr_current" ]; then
    fail "无法读取 $qr_dev 当前队列；备份已保留"
    return
  fi
  if [ "$qr_current" = "$QD_ORIGINAL" ]; then
    rm -f "$qr_state"
    return 0
  fi
  if [ "$qr_current" != "$QD_EXPECTED" ]; then
    report "$qr_dev 队列当前值已不属于模块，保留外部修改"
    rm -f "$qr_state"
    return 0
  fi
  if ! tc qdisc replace dev "$qr_dev" root "$QD_ORIGINAL" 2>/dev/null || \
    [ "$(qdisc_root_type "$qr_dev")" != "$QD_ORIGINAL" ]; then
    fail "$qr_dev 原队列恢复失败；备份已保留，重启也会恢复"
    return
  fi
  rm -f "$qr_state"
  report "$qr_dev 队列已恢复为 $QD_ORIGINAL"
}

apply_qdisc() {
  if [ "$QDISC_ENABLED" != "1" ]; then
    restore_qdisc
    return
  fi
  command -v tc >/dev/null 2>&1 || { report "系统没有 tc，跳过可选队列调度"; return 0; }
  for qa_path in "$SYS_CLASS_NET"/*; do
    [ -e "$qa_path" ] || continue
    qa_dev=${qa_path##*/}
    is_gt7_netdev "$qa_dev" || continue
    netdev_up "$qa_dev" || continue
    qdisc_apply_dev "$qa_dev"
  done
}

restore_qdisc() {
  if ! command -v tc >/dev/null 2>&1; then
    for qr_state in "$STATE_DIR"/qdisc/*.state; do
      [ -f "$qr_state" ] || continue
      fail "tc 不可用，无法确认 qdisc 恢复；备份已保留"
      return
    done
    return 0
  fi
  for qr_state in "$STATE_DIR"/qdisc/*.state; do
    [ -f "$qr_state" ] || continue
    qr_file=${qr_state##*/}
    qdisc_restore_dev "${qr_file%.state}" || true
  done
}

qdisc_status() {
  command -v tc >/dev/null 2>&1 || { echo "Qdisc: tc 不可用"; return 0; }
  for qs_path in "$SYS_CLASS_NET"/*; do
    [ -e "$qs_path" ] || continue
    qs_dev=${qs_path##*/}
    is_gt7_netdev "$qs_dev" || continue
    netdev_up "$qs_dev" || continue
    qs_type=$(qdisc_root_type "$qs_dev" 2>/dev/null)
    qs_owned=no
    [ -f "$STATE_DIR/qdisc/$qs_dev.state" ] && qs_owned=yes
    printf 'Qdisc: dev=%s root=%s owned=%s\n' "$qs_dev" "${qs_type:-未知}" "$qs_owned"
  done
}
