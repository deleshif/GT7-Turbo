#!/system/bin/sh

# TelephonyManager.NETWORK_TYPE_BITMASK_NR = 1 << 19。
# 只操作这个公开标准位，不使用 33/11/9 等整机固定掩码。
NR_BIT=524288

phone_get_mask() {
  pgm_sid=$1
  pgm_out=$(cmd phone get-allowed-network-types-for-users -s "$pgm_sid" 2>/dev/null) || return 1
  pgm_out=$(printf '%s' "$pgm_out" | tr -d '\r')
  case "$pgm_out" in
    'Allowed network types for users: '*) pgm_out=${pgm_out#Allowed network types for users: } ;;
    'Allowed network types for user: '*) pgm_out=${pgm_out#Allowed network types for user: } ;;
  esac
  set -- $pgm_out
  [ "$#" -eq 1 ] || return 1
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s\n' "$1"
}

phone_set_mask() {
  psm_sid=$1
  psm_mask=$2
  case "$psm_sid$psm_mask" in ''|*[!0-9]*) return 1 ;; esac
  cmd phone set-allowed-network-types-for-users -s "$psm_sid" -m "$psm_mask" >/dev/null 2>&1 || return 1
  [ "$(phone_get_mask "$psm_sid")" = "$psm_mask" ]
}

phone_active_subs() {
  pas_out=$(cmd phone get-active-sub-id-list 2>/dev/null) || return 1
  pas_out=$(printf '%s' "$pas_out" | tr -d '[],\r')
  set -- $pas_out
  [ "$#" -gt 0 ] || return 1
  for pas_sid in "$@"; do
    case "$pas_sid" in ''|*[!0-9]*|0) return 1 ;; esac
  done
  for pas_sid in "$@"; do printf '%s\n' "$pas_sid"; done
}

network_restore_one() {
  nr_sid=$1
  case "$nr_sid" in ''|*[!0-9]*) return 1 ;; esac
  nr_base="$STATE_DIR/network-mode/$nr_sid"
  [ -f "$nr_base.original" ] || return 0
  nr_original=$(cat "$nr_base.original" 2>/dev/null)
  nr_expected=$(cat "$nr_base.expected" 2>/dev/null)
  case "$nr_original" in ''|*[!0-9]*) fail "网络制式备份损坏：subId=$nr_sid"; return 1 ;; esac
  case "$nr_expected" in ''|*[!0-9]*) fail "网络制式备份缺少已应用值：subId=$nr_sid"; return 1 ;; esac
  nr_current=$(phone_get_mask "$nr_sid")
  if [ -z "$nr_current" ]; then
    fail "无法读取 subId=$nr_sid 的网络制式；备份已保留"
    return 1
  fi
  if [ "$nr_current" = "$nr_original" ]; then
    rm -f "$nr_base.original" "$nr_base.expected" "$nr_base.mode"
    return 0
  fi
  if [ "$nr_current" != "$nr_expected" ]; then
    report "subId=$nr_sid 的网络制式已被外部修改，保留新值"
    rm -f "$nr_base.original" "$nr_base.expected" "$nr_base.mode"
    return 0
  fi
  if ! phone_set_mask "$nr_sid" "$nr_original"; then
    fail "subId=$nr_sid 网络制式恢复失败；备份已保留"
    return 1
  fi
  rm -f "$nr_base.original" "$nr_base.expected" "$nr_base.mode"
  report "subId=$nr_sid 网络制式已恢复原值"
}

restore_network_modes() {
  for rn_original in "$STATE_DIR"/network-mode/*.original; do
    [ -f "$rn_original" ] || continue
    rn_file=${rn_original##*/}
    network_restore_one "${rn_file%.original}" || true
  done
}

network_apply_sub() {
  na_sid=$1
  na_current=$(phone_get_mask "$na_sid")
  if [ -z "$na_current" ]; then
    fail "cmd phone 无法返回 subId=$na_sid 的可识别数字掩码，未修改"
    return
  fi
  na_base="$STATE_DIR/network-mode/$na_sid"
  if [ -f "$na_base.original" ]; then
    na_original=$(cat "$na_base.original" 2>/dev/null)
    na_expected=$(cat "$na_base.expected" 2>/dev/null)
    case "$na_original" in ''|*[!0-9]*) fail "网络制式备份损坏：subId=$na_sid"; return ;; esac
    case "$na_expected" in ''|*[!0-9]*) fail "网络制式备份缺少已应用值：subId=$na_sid"; return ;; esac
    if [ "$na_current" != "$na_expected" ] && [ "$na_current" != "$na_original" ]; then
      report "subId=$na_sid 网络制式已被外部修改，未覆盖"
      return 0
    fi
  fi

  case "$NETWORK_MODE" in
    auto5g) na_target=$((na_current | NR_BIT)) ;;
    lte_auto) na_target=$((na_current & ~NR_BIT)) ;;
    *) return 1 ;;
  esac
  if [ "$na_target" = "$na_current" ]; then
    # 原本已经符合目标时不接管，也不在 reset 时改写用户原值。
    if [ -f "$na_base.original" ]; then
      printf '%s\n' "$NETWORK_MODE" >"$na_base.mode"
    fi
    return 0
  fi
  if [ ! -f "$na_base.original" ]; then
    printf '%s\n' "$na_current" >"$na_base.original" || { fail "无法备份 subId=$na_sid 网络制式"; return; }
  fi
  # 先落盘预期值，再写 Telephony；即使读回阶段中断，reset 仍能识别并恢复。
  printf '%s\n' "$na_target" >"$na_base.expected" || { fail "无法保存 subId=$na_sid 已应用值"; return; }
  printf '%s\n' "$NETWORK_MODE" >"$na_base.mode" || { fail "无法保存 subId=$na_sid 模式"; return; }
  if ! phone_set_mask "$na_sid" "$na_target"; then
    fail "subId=$na_sid 网络制式写入或读回失败"
    return
  fi
  chmod 0600 "$na_base.original" "$na_base.expected" "$na_base.mode" 2>/dev/null || true
  report "subId=$na_sid 已应用 $NETWORK_MODE：$na_current -> $na_target（其余 RAT 位保留）"
}

apply_network_mode() {
  if [ "$NETWORK_MODE" = "system" ]; then
    restore_network_modes
    return
  fi
  na_subs=$(phone_active_subs)
  na_retry=0
  while [ -z "$na_subs" ] && [ "${BOOT_MODE:-0}" = "1" ] && [ "$na_retry" -lt 3 ]; do
    # 仅开机阶段等待 Telephony 初始化，不是常驻轮询。
    sleep 5
    na_subs=$(phone_active_subs)
    na_retry=$((na_retry + 1))
  done
  if [ -z "$na_subs" ]; then
    fail "无法取得活动 subId 列表，未使用硬编码卡槽或掩码"
    return
  fi
  for na_sid in $na_subs; do
    network_apply_sub "$na_sid"
  done
}

network_mode_status() {
  ns_subs=$(phone_active_subs 2>/dev/null)
  if [ -z "$ns_subs" ]; then
    echo "NetworkMode: active subId 列表不可用"
    return 0
  fi
  for ns_sid in $ns_subs; do
    ns_mask=$(phone_get_mask "$ns_sid" 2>/dev/null)
    ns_owned=no
    [ -f "$STATE_DIR/network-mode/$ns_sid.original" ] && ns_owned=yes
    printf 'NetworkMode: subId=%s mask=%s owned=%s\n' "$ns_sid" "${ns_mask:-不可用}" "$ns_owned"
  done
}
