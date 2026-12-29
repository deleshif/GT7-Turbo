#!/system/bin/sh

dns_get_mode() {
  settings get global private_dns_mode 2>/dev/null
}

dns_get_specifier() {
  settings get global private_dns_specifier 2>/dev/null
}

dns_valid_values() {
  case "$1" in null|off|hostname|opportunistic) ;; *) return 1 ;; esac
  if [ "$2" != "null" ] && ! valid_dns_host "$2"; then return 1; fi
  if [ "$1" = "hostname" ] && [ "$2" = "null" ]; then return 1; fi
  return 0
}

dns_load_state() {
  DNS_BEFORE_MODE=
  DNS_BEFORE_SPEC=
  DNS_OWNED_MODE=
  DNS_OWNED_SPEC=
  DNS_VERSION=
  while IFS='=' read -r dns_key dns_value; do
    case "$dns_key" in
      version) DNS_VERSION=$dns_value ;;
      before_mode) DNS_BEFORE_MODE=$dns_value ;;
      before_specifier) DNS_BEFORE_SPEC=$dns_value ;;
      owned_mode) DNS_OWNED_MODE=$dns_value ;;
      owned_specifier) DNS_OWNED_SPEC=$dns_value ;;
    esac
  done <"$DNS_STATE_FILE"
  [ "$DNS_VERSION" = "1" ] || return 1
  dns_valid_values "$DNS_BEFORE_MODE" "$DNS_BEFORE_SPEC" || return 1
  dns_valid_values "$DNS_OWNED_MODE" "$DNS_OWNED_SPEC" || return 1
  return 0
}

dns_save_state() {
  dns_valid_values "$DNS_BEFORE_MODE" "$DNS_BEFORE_SPEC" || return 1
  dns_valid_values "$DNS_OWNED_MODE" "$DNS_OWNED_SPEC" || return 1
  dns_tmp="$DNS_STATE_FILE.tmp"
  {
    printf 'version=1\n'
    printf 'before_mode=%s\n' "$DNS_BEFORE_MODE"
    printf 'before_specifier=%s\n' "$DNS_BEFORE_SPEC"
    printf 'owned_mode=%s\n' "$DNS_OWNED_MODE"
    printf 'owned_specifier=%s\n' "$DNS_OWNED_SPEC"
  } >"$dns_tmp" || return 1
  chmod 0600 "$dns_tmp" 2>/dev/null || true
  mv "$dns_tmp" "$DNS_STATE_FILE"
}

dns_write_raw() {
  dwr_mode=$1
  dwr_spec=$2
  dns_valid_values "$dwr_mode" "$dwr_spec" || return 1
  if [ "$dwr_spec" = "null" ]; then
    settings delete global private_dns_specifier >/dev/null 2>&1 || return 1
  else
    settings put global private_dns_specifier "$dwr_spec" >/dev/null 2>&1 || return 1
  fi
  if [ "$dwr_mode" = "null" ]; then
    settings delete global private_dns_mode >/dev/null 2>&1 || return 1
  else
    settings put global private_dns_mode "$dwr_mode" >/dev/null 2>&1 || return 1
  fi
  [ "$(dns_get_mode)" = "$dwr_mode" ] && [ "$(dns_get_specifier)" = "$dwr_spec" ]
}

apply_dns() {
  if [ "$PRIVATE_DNS_MODE" = "system" ]; then
    release_dns 0
    return
  fi
  if vpn_active; then
    report "VPN 活跃：暂不接管私人 DNS，等待 VPN 断开事件"
    return 0
  fi

  ad_mode=$(dns_get_mode)
  ad_spec=$(dns_get_specifier)
  if ! dns_valid_values "$ad_mode" "$ad_spec"; then
    fail "无法识别当前私人 DNS 状态，未修改"
    return
  fi
  ad_had_state=0
  if [ -f "$DNS_STATE_FILE" ]; then
    if ! dns_load_state; then
      fail "私人 DNS 备份损坏，未修改"
      return
    fi
    ad_had_state=1
    if [ "$ad_mode" != "$DNS_OWNED_MODE" ] || [ "$ad_spec" != "$DNS_OWNED_SPEC" ]; then
      if [ "$ad_mode" != "$DNS_BEFORE_MODE" ] || [ "$ad_spec" != "$DNS_BEFORE_SPEC" ]; then
        report "私人 DNS 已被外部修改，保留用户的新值"
        return 0
      fi
    elif [ "$DNS_OWNED_MODE" = "hostname" ] && [ "$DNS_OWNED_SPEC" = "$PRIVATE_DNS_HOST" ]; then
      # 网络事件重复触发时，已达标就不再写 settings。
      return 0
    fi
  else
    # 设备原本就是目标值时不声称所有权，reset 不应删除用户原设置。
    if [ "$ad_mode" = "hostname" ] && [ "$ad_spec" = "$PRIVATE_DNS_HOST" ]; then
      log_msg "私人 DNS 已是目标值，无需接管"
      return 0
    fi
    DNS_BEFORE_MODE=$ad_mode
    DNS_BEFORE_SPEC=$ad_spec
  fi

  ad_old_mode=$ad_mode
  ad_old_spec=$ad_spec
  DNS_OWNED_MODE=hostname
  DNS_OWNED_SPEC=$PRIVATE_DNS_HOST
  if ! dns_write_raw "$DNS_OWNED_MODE" "$DNS_OWNED_SPEC"; then
    fail "私人 DNS 写入或读回失败，尝试回滚"
    dns_write_raw "$ad_old_mode" "$ad_old_spec" || fail "私人 DNS 回滚失败"
    return
  fi
  if ! dns_save_state; then
    fail "私人 DNS 状态保存失败，尝试回滚"
    dns_write_raw "$ad_old_mode" "$ad_old_spec" || fail "私人 DNS 回滚失败"
    return
  fi
  report "私人 DNS（DoT）已应用：$PRIVATE_DNS_HOST"
}

release_dns() {
  rd_explicit=$1
  [ -f "$DNS_STATE_FILE" ] || return 0
  if vpn_active; then
    if [ "$rd_explicit" = "1" ]; then
      fail "VPN 活跃，稍后重试私人 DNS 恢复"
    else
      report "VPN 活跃：私人 DNS 恢复已延后，等待 VPN 断开事件"
    fi
    return 0
  fi
  if ! dns_load_state; then
    fail "私人 DNS 备份损坏，未自动恢复"
    return
  fi
  rd_mode=$(dns_get_mode)
  rd_spec=$(dns_get_specifier)
  if ! dns_valid_values "$rd_mode" "$rd_spec"; then
    fail "无法读取当前私人 DNS；备份已保留"
    return
  fi
  if [ "$rd_mode" = "$DNS_BEFORE_MODE" ] && [ "$rd_spec" = "$DNS_BEFORE_SPEC" ]; then
    rm -f "$DNS_STATE_FILE"
    return 0
  fi
  if [ "$rd_mode" != "$DNS_OWNED_MODE" ] || [ "$rd_spec" != "$DNS_OWNED_SPEC" ]; then
    report "私人 DNS 当前值已不属于模块，保留外部修改"
    rm -f "$DNS_STATE_FILE"
    return 0
  fi
  if ! dns_write_raw "$DNS_BEFORE_MODE" "$DNS_BEFORE_SPEC"; then
    fail "私人 DNS 原值恢复失败，备份已保留"
    return
  fi
  rm -f "$DNS_STATE_FILE"
  report "私人 DNS 已恢复到模块接管前的值"
}

dns_status() {
  printf 'PrivateDNS: mode=%s host=%s vpn=%s owned=%s\n' \
    "$(dns_get_mode)" "$(dns_get_specifier)" \
    "$(if vpn_active; then echo yes; else echo no; fi)" \
    "$(if [ -f "$DNS_STATE_FILE" ]; then echo yes; else echo no; fi)"
}
