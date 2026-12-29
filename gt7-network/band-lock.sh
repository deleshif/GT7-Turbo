#!/system/bin/sh

# GT7 / MediaTek band lock. Only the EPBSEH band interface is accepted.
# No cell lock, ARFCN lock, vendor smart-radio property or fixed full-device mask.
BL_DIR="$STATE_DIR/band-lock"

bl_valid_node() {
  case "$1:$2" in
    1:/dev/radio/pttycmd1|1:/dev/radio/atci1|1:/dev/radio/pttyeng|1:/dev/radio/atci-serv-fw|1:/dev/ttyC0|2:/dev/radio/ptty2cmd1|2:/dev/radio/atci2) return 0 ;;
    *) return 1 ;;
  esac
}

# Send one AT command over a MediaTek character device. No socket or native binary.
# mksh read -t supplies the bounded read timeout; every command ends at OK/ERROR.
bl_send() {
  bs_node=$1
  bs_command=$2
  case "$bs_command" in *[!A-Za-z0-9+,=?\"]*|'') return 2 ;; esac
  (
    exec 3<>"$bs_node" 2>/dev/null || exit 1
    bs_i=0
    while [ "$bs_i" -lt 64 ]; do
      IFS= read -r -t 1 bs_stale <&3 || break
      bs_i=$((bs_i + 1))
    done
    printf '%s\r' "$bs_command" >&3 || exit 1
    bs_i=0
    bs_final=0
    while [ "$bs_i" -lt 128 ]; do
      IFS= read -r -t 8 bs_line <&3 || break
      bs_i=$((bs_i + 1))
      bs_line=${bs_line%$(printf '\r')}
      [ -z "$bs_line" ] && continue
      [ "$bs_line" = "$bs_command" ] && continue
      printf '%s\n' "$bs_line"
      case "$bs_line" in
        OK) bs_final=1; break ;;
        ERROR|+CME\ ERROR*|+CMS\ ERROR*) bs_final=2; break ;;
      esac
    done
    [ "$bs_final" = "1" ] && exit 0
    [ "$bs_final" = "2" ] && exit 4
    exit 124
  )
}

bl_find_node() {
  bf_sim=$1
  BL_NODE=
  for bf_node in /dev/radio/pttycmd1 /dev/radio/atci1 /dev/radio/pttyeng /dev/radio/atci-serv-fw /dev/ttyC0 /dev/radio/ptty2cmd1 /dev/radio/atci2; do
    bl_valid_node "$bf_sim" "$bf_node" || continue
    [ -e "$bf_node" ] || continue
    bf_reply=$(bl_send "$bf_node" AT 2>/dev/null) || continue
    BL_NODE=$bf_node
    return 0
  done
  return 1
}

# Canonical form: four unquoted hex fields; GSM/UMTS are 8 digits, LTE is 24.
# NR retains whole 32-bit words and is padded to the supported word count later.
bl_canonical() {
  bc_reply=$1
  bc_line=
  while IFS= read -r bc_row; do
    case "$bc_row" in +EPBSEH:*) bc_line=${bc_row#+EPBSEH:}; break ;; esac
  done <<EOF_BL_REPLY
$bc_reply
EOF_BL_REPLY
  [ -n "$bc_line" ] || return 1
  bc_old_ifs=$IFS
  IFS=,
  set -- $bc_line
  IFS=$bc_old_ifs
  [ "$#" -eq 4 ] || return 1
  bc_out=
  bc_index=0
  for bc_field in "$@"; do
    bc_field=$(printf '%s' "$bc_field" | tr -d ' \"')
    case "$bc_field" in *[!0-9A-Fa-f]*) return 1 ;; esac
    case "$bc_index" in
      0|1) [ "${#bc_field}" -le 8 ] || return 1; bc_target=8 ;;
      2) [ "${#bc_field}" -le 24 ] || return 1; bc_target=24 ;;
      3)
        [ -n "$bc_field" ] || return 1
        [ "${#bc_field}" -le 128 ] || return 1
        bc_target=$(((${#bc_field} + 7) / 8 * 8))
        ;;
    esac
    while [ "${#bc_field}" -lt "$bc_target" ]; do bc_field=${bc_field}0; done
    bc_out="$bc_out,$bc_field"
    bc_index=$((bc_index + 1))
  done
  printf '%s\n' "${bc_out#,}"
}

bl_split4() {
  case "$1" in *,*,*,*) ;; *) return 1 ;; esac
  case "$1" in *,*,*,*,*) return 1 ;; esac
  BL_F1=${1%%,*}
  bl_rest=${1#*,}
  BL_F2=${bl_rest%%,*}
  bl_rest=${bl_rest#*,}
  BL_F3=${bl_rest%%,*}
  BL_F4=${bl_rest#*,}
  case "$BL_F4" in *,*) return 1 ;; esac
  return 0
}

bl_valid_mask4() {
  bl_split4 "$1" || return 1
  case "$1" in *[!0-9A-Fa-f,]*) return 1 ;; esac
  [ "${#BL_F1}" = "8" ] && [ "${#BL_F2}" = "8" ] && [ "${#BL_F3}" = "24" ] || return 1
  [ "${#BL_F4}" -ge 8 ] && [ "${#BL_F4}" -le 128 ] || return 1
  [ "$((${#BL_F4} % 8))" = "0" ] || return 1
  return 0
}

bl_pad_nr() {
  bp_current=$1
  bp_supported=$2
  bl_split4 "$bp_current" || return 1
  bp_nr=$BL_F4
  bl_split4 "$bp_supported" || return 1
  bp_supported_nr=$BL_F4
  bp_count=${#bp_supported_nr}
  [ "${#bp_nr}" -le "$bp_count" ] || return 1
  while [ "${#bp_nr}" -lt "$bp_count" ]; do bp_nr=${bp_nr}00000000; done
  bl_split4 "$bp_current"
  printf '%s,%s,%s,%s\n' "$BL_F1" "$BL_F2" "$BL_F3" "$bp_nr"
}

bl_hex_word() {
  bh_hex=$1
  bh_index=$2
  bh_offset=$((bh_index * 8))
  bh_word=${bh_hex:$bh_offset:8}
  [ "${#bh_word}" = "8" ] || return 1
  printf '%s\n' "$((16#$bh_word))"
}

bl_bands_to_hex() {
  bb_bands=$1
  bb_count=$2
  case "$bb_bands" in ''|,*|*,|*,,*|*[!0-9,]*) return 1 ;; esac
  case "$bb_count" in ''|*[!0-9]*|0) return 1 ;; esac
  bb_words=
  bb_i=0
  while [ "$bb_i" -lt "$bb_count" ]; do bb_words="$bb_words 0"; bb_i=$((bb_i + 1)); done
  bb_old_ifs=$IFS
  IFS=,
  set -- $bb_bands
  IFS=$bb_old_ifs
  [ "$#" -gt 0 ] || return 1
  for bb_band in "$@"; do
    case "$bb_band" in ''|*[!0-9]*|0|0*) return 1 ;; esac
    [ "${#bb_band}" -le 3 ] || return 1
    [ "$bb_band" -le "$((bb_count * 32))" ] || return 1
    bb_index=$(( (bb_band - 1) / 32 ))
    bb_bit=$(( (bb_band - 1) % 32 ))
    bb_new=
    bb_i=0
    for bb_word in $bb_words; do
      if [ "$bb_i" = "$bb_index" ]; then bb_word=$((bb_word | (1 << bb_bit))); fi
      bb_new="$bb_new $bb_word"
      bb_i=$((bb_i + 1))
    done
    bb_words=$bb_new
  done
  bb_hex=
  for bb_word in $bb_words; do
    bb_hex="$bb_hex$(printf '%08x' "$bb_word")"
  done
  printf '%s\n' "$bb_hex"
}

bl_check_supported() {
  bc_bands=$1
  bc_hex=$2
  case "$bc_bands" in ''|,*|*,|*,,*|*[!0-9,]*) return 1 ;; esac
  case "$bc_hex" in ''|*[!0-9A-Fa-f]*) return 1 ;; esac
  bc_old_ifs=$IFS
  IFS=,
  set -- $bc_bands
  IFS=$bc_old_ifs
  for bc_band in "$@"; do
    case "$bc_band" in ''|*[!0-9]*|0|0*) return 1 ;; esac
    [ "${#bc_band}" -le 3 ] || return 1
    bc_index=$(( (bc_band - 1) / 32 ))
    bc_bit=$(( (bc_band - 1) % 32 ))
    bc_word=$(bl_hex_word "$bc_hex" "$bc_index") || return 1
    [ "$((bc_word & (1 << bc_bit)))" != "0" ] || return 1
  done
  return 0
}

bl_hex_to_bands() {
  bh_hex=$1
  bh_count=$((${#bh_hex} / 8))
  bh_i=0
  bh_out=
  while [ "$bh_i" -lt "$bh_count" ]; do
    bh_word=$(bl_hex_word "$bh_hex" "$bh_i") || return 1
    bh_bit=0
    while [ "$bh_bit" -lt 32 ]; do
      if [ "$((bh_word & (1 << bh_bit)))" != "0" ]; then
        bh_out="$bh_out,$((bh_i * 32 + bh_bit + 1))"
      fi
      bh_bit=$((bh_bit + 1))
    done
    bh_i=$((bh_i + 1))
  done
  printf '%s\n' "${bh_out#,}"
}

bl_read() {
  br_node=$1
  br_supported_reply=$(bl_send "$br_node" 'AT+EPBSEH=?') || return 1
  br_current_reply=$(bl_send "$br_node" 'AT+EPBSEH?') || return 1
  BL_SUPPORTED=$(bl_canonical "$br_supported_reply") || return 1
  br_current=$(bl_canonical "$br_current_reply") || return 1
  BL_CURRENT=$(bl_pad_nr "$br_current" "$BL_SUPPORTED") || return 1
  return 0
}

bl_read_current_like() {
  brc_node=$1
  brc_like=$2
  brc_reply=$(bl_send "$brc_node" 'AT+EPBSEH?') || return 1
  brc_current=$(bl_canonical "$brc_reply") || return 1
  BL_CURRENT=$(bl_pad_nr "$brc_current" "$brc_like") || return 1
}

bl_write() {
  bw_node=$1
  bl_valid_mask4 "$2" || return 1
  bl_split4 "$2" || return 1
  bw_reply=$(bl_send "$bw_node" "AT+EPBSEH=\"$BL_F1\",\"$BL_F2\",\"$BL_F3\",\"$BL_F4\"") || return 1
  return 0
}

bl_load_state() {
  BL_BEFORE=
  BL_APPLIED=
  BL_STATE_NODE=
  BL_STATE_VERSION=
  while IFS='=' read -r bl_key bl_value; do
    case "$bl_key" in
      version) BL_STATE_VERSION=$bl_value ;;
      node) BL_STATE_NODE=$bl_value ;;
      before) BL_BEFORE=$bl_value ;;
      applied) BL_APPLIED=$bl_value ;;
    esac
  done <"$BL_DIR/sim$1.state"
  [ "$BL_STATE_VERSION" = "1" ] || return 1
  bl_valid_node "$1" "$BL_STATE_NODE" || return 1
  bl_valid_mask4 "$BL_BEFORE" || return 1
  bl_split4 "$BL_BEFORE"
  bl_before_nr_len=${#BL_F4}
  bl_valid_mask4 "$BL_APPLIED" || return 1
  bl_split4 "$BL_APPLIED"
  [ "$bl_before_nr_len" = "${#BL_F4}" ] || return 1
  return 0
}

bl_save_state() {
  bss_sim=$1
  bl_valid_mask4 "$BL_BEFORE" && bl_valid_mask4 "$BL_APPLIED" || return 1
  bss_tmp="$BL_DIR/sim$bss_sim.state.tmp"
  {
    printf 'version=1\nnode=%s\nbefore=%s\napplied=%s\n' \
      "$BL_NODE" "$BL_BEFORE" "$BL_APPLIED"
  } >"$bss_tmp" || return 1
  chmod 0600 "$bss_tmp" 2>/dev/null || true
  mv "$bss_tmp" "$BL_DIR/sim$bss_sim.state"
}

bl_set() {
  bset_sim=$1
  bset_lte=$2
  bset_nr=$3
  bl_find_node "$bset_sim" || { fail "SIM$bset_sim 没有可访问的 MTK AT 通道，未锁频"; return; }
  bl_read "$BL_NODE" || { fail "SIM$bset_sim 不支持或无法读取 EPBSEH，未锁频"; return; }
  bset_supported=$BL_SUPPORTED
  bset_current=$BL_CURRENT
  bl_split4 "$bset_supported" || { fail "EPBSEH 支持掩码格式异常"; return; }
  bset_sup_lte=$BL_F3
  bset_sup_nr=$BL_F4
  bl_split4 "$bset_current"
  bset_target="$BL_F1,$BL_F2,$BL_F3,$BL_F4"

  if [ -f "$BL_DIR/sim$bset_sim.state" ]; then
    bl_load_state "$bset_sim" || { fail "SIM$bset_sim 锁频备份损坏，未修改"; return; }
    if [ "$bset_current" != "$BL_APPLIED" ] && [ "$bset_current" != "$BL_BEFORE" ]; then
      report "SIM$bset_sim 频段已被外部修改，保留新值"
      return 0
    fi
    bset_before=$BL_BEFORE
  else
    bset_before=$bset_current
  fi

  bl_split4 "$bset_target"
  if [ -n "$bset_lte" ]; then
    if [ "$bset_lte" = "all" ]; then
      bset_lte_hex=$bset_sup_lte
    else
      bl_check_supported "$bset_lte" "$bset_sup_lte" || { fail "LTE 列表为空、非法或包含设备未声明支持的频段"; return; }
      bset_lte_hex=$(bl_bands_to_hex "$bset_lte" 3) || { fail "LTE 频段仅支持 1-96"; return; }
    fi
    bset_target="$BL_F1,$BL_F2,$bset_lte_hex,$BL_F4"
  fi
  if [ -n "$bset_nr" ]; then
    bl_split4 "$bset_target"
    if [ "$bset_nr" = "all" ]; then
      bset_nr_hex=$bset_sup_nr
    else
      bl_check_supported "$bset_nr" "$bset_sup_nr" || { fail "NR 列表为空、非法或包含设备未声明支持的频段"; return; }
      bset_nr_hex=$(bl_bands_to_hex "$bset_nr" "$((${#bset_sup_nr} / 8))") || { fail "NR 频段超出 EPBSEH 支持范围"; return; }
    fi
    bset_target="$BL_F1,$BL_F2,$BL_F3,$bset_nr_hex"
  fi
  if [ "$bset_target" = "$bset_current" ]; then
    report "SIM$bset_sim 已经是目标频段，无需写入"
    return 0
  fi

  BL_BEFORE=$bset_before
  BL_APPLIED=$bset_target
  bl_save_state "$bset_sim" || { fail "无法保存锁频前原值，未修改"; return; }
  if ! bl_write "$BL_NODE" "$bset_target"; then
    fail "SIM$bset_sim 锁频命令未被接受，尝试恢复原值"
    bl_write "$BL_NODE" "$bset_before" || fail "SIM$bset_sim 锁频回滚失败，备份已保留"
    return
  fi
  bl_read_current_like "$BL_NODE" "$bset_target" || { fail "锁频后无法读回，备份已保留"; return; }
  if [ "$BL_CURRENT" != "$bset_target" ]; then
    fail "SIM$bset_sim 锁频读回不一致，尝试恢复原值"
    bl_write "$BL_NODE" "$bset_before" || fail "SIM$bset_sim 锁频回滚失败，备份已保留"
    return
  fi
  report "SIM$bset_sim 锁频段成功；恢复命令：gt7-net.sh bandlock restore --sim $bset_sim --confirm"
}

bl_restore() {
  br_sim=$1
  [ -f "$BL_DIR/sim$br_sim.state" ] || return 0
  bl_load_state "$br_sim" || { fail "SIM$br_sim 锁频备份损坏，未自动恢复"; return; }
  br_node=$BL_STATE_NODE
  br_before=$BL_BEFORE
  br_applied=$BL_APPLIED
  BL_NODE=$br_node
  bl_read_current_like "$br_node" "$br_applied" || { fail "无法读取 SIM$br_sim 当前频段；锁频备份已保留"; return; }
  if [ "$BL_CURRENT" = "$br_before" ]; then
    rm -f "$BL_DIR/sim$br_sim.state"
    return 0
  fi
  if [ "$BL_CURRENT" != "$br_applied" ]; then
    report "SIM$br_sim 当前频段已不属于模块，保留外部修改"
    rm -f "$BL_DIR/sim$br_sim.state"
    return 0
  fi
  bl_write "$br_node" "$br_before" || { fail "SIM$br_sim 原频段恢复失败；备份已保留"; return; }
  bl_read_current_like "$br_node" "$br_before" || { fail "SIM$br_sim 恢复后无法读回；备份已保留"; return; }
  if [ "$BL_CURRENT" != "$br_before" ]; then
    fail "SIM$br_sim 原频段读回不一致；备份已保留"
    return
  fi
  rm -f "$BL_DIR/sim$br_sim.state"
  report "SIM$br_sim 已恢复到模块锁定前的频段"
}

restore_band_locks() {
  for br_state in "$BL_DIR"/sim*.state; do
    [ -f "$br_state" ] || continue
    br_name=${br_state##*/}
    br_sim=${br_name#sim}
    br_sim=${br_sim%.state}
    case "$br_sim" in 1|2) bl_restore "$br_sim" ;; esac
  done
}

bl_probe() {
  bp_sim=$1
  bl_find_node "$bp_sim" || { fail "SIM$bp_sim 未找到可用 AT 通道"; return; }
  bl_read "$BL_NODE" || { fail "通道 $BL_NODE 不支持可识别的 EPBSEH"; return; }
  bl_split4 "$BL_SUPPORTED"
  bp_lte=$(bl_hex_to_bands "$BL_F3")
  bp_nr=$(bl_hex_to_bands "$BL_F4")
  printf 'SIM%s node=%s\nSupported LTE: %s\nSupported NR: %s\n' \
    "$bp_sim" "$BL_NODE" "$bp_lte" "$bp_nr"
  bl_split4 "$BL_CURRENT"
  printf 'Current LTE: %s\nCurrent NR: %s\n' \
    "$(bl_hex_to_bands "$BL_F3")" "$(bl_hex_to_bands "$BL_F4")"
  report "探测只发送 AT 查询，未执行锁频写入"
}

bl_cli() {
  bcli_action=${1:-status}
  [ "$#" -gt 0 ] && shift
  bcli_sim=1
  bcli_lte=
  bcli_nr=
  bcli_confirm=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --sim)
        [ "$#" -ge 2 ] || { echo "--sim 缺少值" >&2; return 2; }
        bcli_sim=$2; shift 2 ;;
      --lte)
        [ "$#" -ge 2 ] || { echo "--lte 缺少值" >&2; return 2; }
        bcli_lte=$2; shift 2 ;;
      --nr)
        [ "$#" -ge 2 ] || { echo "--nr 缺少值" >&2; return 2; }
        bcli_nr=$2; shift 2 ;;
      --confirm) bcli_confirm=1; shift ;;
      *) echo "未知 bandlock 选项：$1" >&2; return 2 ;;
    esac
  done
  case "$bcli_sim" in 1|2) ;; *) echo "--sim 只能为 1 或 2" >&2; return 2 ;; esac
  mkdir -p "$BL_DIR" || return 1
  case "$bcli_action" in
    probe|status)
      [ "$bcli_confirm" = "0" ] && [ -z "$bcli_lte$bcli_nr" ] || return 2
      bl_probe "$bcli_sim"
      ;;
    set)
      if [ "$bcli_confirm" != "1" ] || [ -z "$bcli_lte$bcli_nr" ]; then
        echo "锁频需要至少一个 --lte/--nr 列表，并显式添加 --confirm" >&2
        return 2
      fi
      bl_set "$bcli_sim" "$bcli_lte" "$bcli_nr"
      ;;
    restore)
      [ "$bcli_confirm" = "1" ] && [ -z "$bcli_lte$bcli_nr" ] || { echo "恢复需要 --confirm，且不接受频段列表" >&2; return 2; }
      bl_restore "$bcli_sim"
      ;;
    *) echo "bandlock 命令：probe|status|set|restore" >&2; return 2 ;;
  esac
  [ "$GT7_FAILURES" = "0" ]
}
