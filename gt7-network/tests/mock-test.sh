#!/system/bin/sh

# 用 shell 函数模拟 settings/cmd/tc/getprop，并把 /proc、/sys 和状态目录重定向到临时目录。
# 不需要 Root、ADB 或手机。可用 Android mksh、bash 或 BusyBox ash 执行。

MODULE_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TEST_ROOT="$MODULE_DIR/tests/.mock"
FAILURES=0
CHECKS=0
MOCK_MODEL=RMX6688
MOCK_SUBS='[2]'
MOCK_PHONE_SET_FAIL=0
MOCK_SETTINGS_FAIL=0
MOCK_TC_SHOW_FAIL=0
MOCK_PHONE_PREFIX=0

case "$TEST_ROOT" in */gt7-network/tests/.mock) ;; *) echo "Unsafe test path" >&2; exit 1 ;; esac

getprop() {
  case "$1" in
    ro.product.model) printf '%s\n' "$MOCK_MODEL" ;;
    ro.build.version.release) echo 17 ;;
    ro.build.version.oplusrom) echo V17.0.0 ;;
    sys.boot_completed) echo 1 ;;
    *) echo '' ;;
  esac
}

id() {
  [ "$1" = "-u" ] && { echo 0; return 0; }
  echo 'uid=0(root)'
}

settings() {
  [ "$MOCK_SETTINGS_FAIL" = "1" ] && return 1
  st_op=$1
  st_ns=$2
  st_key=$3
  st_value=$4
  [ "$st_ns" = "global" ] || return 1
  st_file="$TEST_ROOT/settings/$st_key"
  case "$st_op" in
    get) if [ -f "$st_file" ]; then cat "$st_file"; else echo null; fi ;;
    put) printf '%s\n' "$st_value" >"$st_file" ;;
    delete) rm -f "$st_file" ;;
    *) return 1 ;;
  esac
}

cmd() {
  [ "$1" = "phone" ] || return 1
  cm_op=$2
  case "$cm_op" in
    get-active-sub-id-list) printf '%s\n' "$MOCK_SUBS"; return 0 ;;
    get-allowed-network-types-for-users|set-allowed-network-types-for-users) ;;
    *) return 1 ;;
  esac
  shift 2
  cm_sid=
  cm_mask=
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -s) cm_sid=$2; shift 2 ;;
      -m) cm_mask=$2; shift 2 ;;
      *) return 1 ;;
    esac
  done
  case "$cm_sid" in ''|*[!0-9]*) return 1 ;; esac
  if [ "$cm_op" = "get-allowed-network-types-for-users" ]; then
    if [ "$MOCK_PHONE_PREFIX" = "1" ]; then
      printf 'Allowed network types for users: '
    fi
    cat "$TEST_ROOT/phone/$cm_sid" 2>/dev/null
    return $?
  fi
  [ "$MOCK_PHONE_SET_FAIL" = "1" ] && return 1
  case "$cm_mask" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s\n' "$cm_mask" >"$TEST_ROOT/phone/$cm_sid"
  echo success
}

tc() {
  if [ "$1" = "qdisc" ] && [ "$2" = "show" ] && [ "$3" = "dev" ]; then
    [ "$MOCK_TC_SHOW_FAIL" = "1" ] && return 1
    [ -f "$TEST_ROOT/tc/$4" ] || return 1
    printf 'qdisc %s 0: root refcnt 2\n' "$(cat "$TEST_ROOT/tc/$4")"
    return 0
  fi
  if [ "$1" = "qdisc" ] && [ "$2" = "replace" ] && [ "$3" = "dev" ] && [ "$5" = "root" ]; then
    case "$6" in fq_codel|fq|pfifo_fast|pfifo|bfifo|sfq) ;; *) return 1 ;; esac
    printf '%s\n' "$6" >"$TEST_ROOT/tc/$4"
    return 0
  fi
  return 1
}

reset_fixture() {
  rm -rf "$TEST_ROOT"
  mkdir -p "$TEST_ROOT/proc/net/core" "$TEST_ROOT/proc/net/ipv4" "$TEST_ROOT/runtime" \
    "$TEST_ROOT/sys/wlan0" "$TEST_ROOT/settings" "$TEST_ROOT/phone" "$TEST_ROOT/tc"
  export GT7_NET_MODULE_DIR="$MODULE_DIR"
  export GT7_NET_STATE_DIR="$TEST_ROOT/state"
  export GT7_NET_PROC_SYS_ROOT="$TEST_ROOT/proc"
  export GT7_NET_SYS_CLASS_NET="$TEST_ROOT/sys"
  export GT7_NET_RUNTIME_DIR="$TEST_ROOT/runtime"
  MOCK_MODEL=RMX6688
  MOCK_SUBS='[2]'
  MOCK_PHONE_SET_FAIL=0
  MOCK_SETTINGS_FAIL=0
  MOCK_TC_SHOW_FAIL=0
  MOCK_PHONE_PREFIX=0

  printf 'cubic\n' >"$TEST_ROOT/proc/net/ipv4/tcp_congestion_control"
  printf 'reno cubic bbr\n' >"$TEST_ROOT/proc/net/ipv4/tcp_available_congestion_control"
  printf '2\n' >"$TEST_ROOT/proc/net/ipv4/tcp_fastopen"
  printf '1\n' >"$TEST_ROOT/proc/net/ipv4/tcp_slow_start_after_idle"
  printf '212992\n' >"$TEST_ROOT/proc/net/core/rmem_max"
  printf '212992\n' >"$TEST_ROOT/proc/net/core/wmem_max"
  printf '4096 131072 6291456\n' >"$TEST_ROOT/proc/net/ipv4/tcp_rmem"
  printf '4096 16384 4194304\n' >"$TEST_ROOT/proc/net/ipv4/tcp_wmem"
  printf '4096\n' >"$TEST_ROOT/proc/net/ipv4/udp_rmem_min"
  printf '4096\n' >"$TEST_ROOT/proc/net/ipv4/udp_wmem_min"
  printf '1000\n' >"$TEST_ROOT/proc/net/core/netdev_max_backlog"
  printf '0x1003\n' >"$TEST_ROOT/sys/wlan0/flags"
  printf '4097\n' >"$TEST_ROOT/phone/2"
  printf 'opportunistic\n' >"$TEST_ROOT/settings/private_dns_mode"
  printf 'pfifo_fast\n' >"$TEST_ROOT/tc/wlan0"

  mkdir -p "$TEST_ROOT/state"
  cp "$MODULE_DIR/config.conf" "$TEST_ROOT/state/config.conf"
}

set_config() {
  sc_key=$1
  sc_value=$2
  sc_tmp="$TEST_ROOT/state/config.tmp"
  while IFS= read -r sc_line; do
    case "$sc_line" in
      "$sc_key="*) printf '%s=%s\n' "$sc_key" "$sc_value" ;;
      *) printf '%s\n' "$sc_line" ;;
    esac
  done <"$TEST_ROOT/state/config.conf" >"$sc_tmp"
  mv "$sc_tmp" "$TEST_ROOT/state/config.conf"
}

run_cli() {
  ( . "$MODULE_DIR/gt7-net.sh" "$@" ) >"$TEST_ROOT/cli.out" 2>&1
  LAST_RC=$?
}

assert_eq() {
  CHECKS=$((CHECKS + 1))
  if [ "$1" != "$2" ]; then
    FAILURES=$((FAILURES + 1))
    printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$3" "$1" "$2"
    [ -f "$TEST_ROOT/cli.out" ] && cat "$TEST_ROOT/cli.out"
  fi
}

assert_file() {
  af_actual=$(cat "$1" 2>/dev/null)
  assert_eq "$2" "$af_actual" "$3"
}

disable_unrelated() {
  set_config SYSCTL_ENABLED 0
  set_config QDISC_ENABLED 0
  set_config PRIVATE_DNS_MODE system
  set_config NETWORK_MODE system
}

# 1. 默认内核参数：能力探测、TFO 按位补开、只升不降和完整恢复。
reset_fixture
run_cli apply
assert_eq 0 "$LAST_RC" 'default apply exits successfully'
assert_file "$TEST_ROOT/proc/net/ipv4/tcp_congestion_control" bbr 'BBR enabled when available'
assert_file "$TEST_ROOT/proc/net/ipv4/tcp_fastopen" 3 'TFO preserves server bit and adds client bit'
assert_file "$TEST_ROOT/proc/net/core/rmem_max" 16777216 'rmem_max raised'
assert_file "$TEST_ROOT/proc/net/ipv4/tcp_rmem" '4096 131072 16777216' 'TCP receive triplet raised'
assert_file "$TEST_ROOT/phone/2" 4097 'default network mode untouched'
assert_eq opportunistic "$(settings get global private_dns_mode)" 'default DNS untouched'
printf '33554432\n' >"$TEST_ROOT/proc/net/core/rmem_max"
run_cli apply
assert_file "$TEST_ROOT/proc/net/core/rmem_max" 33554432 'higher vendor buffer never lowered'
printf 'corrupt=true\n' >>"$TEST_ROOT/state/config.conf"
run_cli reset
assert_eq 0 "$LAST_RC" 'reset works with malformed config'
assert_file "$TEST_ROOT/proc/net/ipv4/tcp_congestion_control" cubic 'congestion control restored'
assert_file "$TEST_ROOT/proc/net/ipv4/tcp_fastopen" 2 'TFO original restored'
assert_file "$TEST_ROOT/proc/net/ipv4/tcp_slow_start_after_idle" 1 'keep-cwnd original restored'
assert_file "$TEST_ROOT/proc/net/ipv4/tcp_rmem" '4096 131072 6291456' 'TCP receive original restored'

# 2. 非 GT7 设备和非法配置必须 fail closed。
reset_fixture
MOCK_MODEL=OTHER
run_cli apply
assert_eq 1 "$LAST_RC" 'unsupported device rejected'
assert_file "$TEST_ROOT/proc/net/ipv4/tcp_congestion_control" cubic 'unsupported device has no writes'
MOCK_MODEL=RMX6688
set_config NETWORK_MODE 4g_only
run_cli apply
assert_eq 2 "$LAST_RC" '4g_only config rejected'
assert_file "$TEST_ROOT/phone/2" 4097 'invalid config cannot change RAT'

# 3. DoT 备份、幂等、原值恢复。
reset_fixture
disable_unrelated
set_config PRIVATE_DNS_MODE dot
set_config PRIVATE_DNS_HOST one.one.one.one
run_cli apply
assert_eq 0 "$LAST_RC" 'DoT apply succeeds'
assert_eq hostname "$(settings get global private_dns_mode)" 'DoT mode applied'
assert_eq one.one.one.one "$(settings get global private_dns_specifier)" 'DoT hostname applied'
run_cli apply
assert_eq 0 "$LAST_RC" 'DoT second apply idempotent'
run_cli reset
assert_eq opportunistic "$(settings get global private_dns_mode)" 'DoT original mode restored'
assert_eq null "$(settings get global private_dns_specifier)" 'absent DoT host restored as absent'

# DNS 读取失败必须保留备份，恢复接口可用后仍可恢复。
run_cli apply
MOCK_SETTINGS_FAIL=1
run_cli reset
assert_eq 1 "$LAST_RC" 'DNS read failure makes reset fail'
assert_eq 1 "$(if [ -f "$TEST_ROOT/state/private-dns.state" ]; then echo 1; else echo 0; fi)" 'DNS backup retained on read failure'
MOCK_SETTINGS_FAIL=0
run_cli reset
assert_eq opportunistic "$(settings get global private_dns_mode)" 'DNS restores after read failure clears'

# 4. VPN 活跃时不写 DNS；外部修改后既不覆盖也不误恢复。
reset_fixture
disable_unrelated
set_config PRIVATE_DNS_MODE dot
set_config PRIVATE_DNS_HOST one.one.one.one
mkdir -p "$TEST_ROOT/sys/tun0"
printf '0x1003\n' >"$TEST_ROOT/sys/tun0/flags"
run_cli apply
assert_eq opportunistic "$(settings get global private_dns_mode)" 'VPN defers DNS ownership'
rm -rf "$TEST_ROOT/sys/tun0"
run_cli apply
assert_eq one.one.one.one "$(settings get global private_dns_specifier)" 'DNS applies after VPN disconnect'
settings put global private_dns_specifier dns.google >/dev/null
run_cli apply
assert_eq dns.google "$(settings get global private_dns_specifier)" 'external DNS change not overwritten'
run_cli reset
assert_eq dns.google "$(settings get global private_dns_specifier)" 'reset preserves external DNS value'

# 5. auto5g/lte_auto 只改 NR 位并保留原始掩码。
reset_fixture
disable_unrelated
set_config NETWORK_MODE auto5g
MOCK_PHONE_PREFIX=1
run_cli apply
assert_eq 0 "$LAST_RC" 'auto5g apply succeeds'
assert_file "$TEST_ROOT/phone/2" 528385 'auto5g only adds NR bit'
run_cli reset
assert_file "$TEST_ROOT/phone/2" 4097 'network mode original restored'
set_config NETWORK_MODE auto5g
run_cli apply
settings put global private_dns_mode off >/dev/null
printf '12345\n' >"$TEST_ROOT/phone/2"
run_cli apply
assert_file "$TEST_ROOT/phone/2" 12345 'external RAT change not overwritten'
run_cli reset
assert_file "$TEST_ROOT/phone/2" 12345 'reset preserves external RAT value'

# 6. 不可信 subId 输出和 Telephony 写入失败均 fail closed。
reset_fixture
disable_unrelated
set_config NETWORK_MODE auto5g
MOCK_SUBS='not-a-sub-id'
run_cli apply
assert_eq 1 "$LAST_RC" 'invalid active subId list rejected'
assert_file "$TEST_ROOT/phone/2" 4097 'invalid subId list causes no RAT write'
MOCK_SUBS='[2]'
MOCK_PHONE_SET_FAIL=1
run_cli apply
assert_eq 1 "$LAST_RC" 'Telephony write failure reported'
assert_file "$TEST_ROOT/phone/2" 4097 'failed Telephony write leaves mask unchanged'
MOCK_PHONE_SET_FAIL=0
run_cli reset
assert_eq 0 "$LAST_RC" 'failed write can be reset cleanly'

# 7. 可选 qdisc 应用和恢复；mq 保持原状。
reset_fixture
disable_unrelated
set_config QDISC_ENABLED 1
run_cli apply
assert_eq 0 "$LAST_RC" 'qdisc apply succeeds'
assert_file "$TEST_ROOT/tc/wlan0" fq_codel 'qdisc probes fq_codel'
run_cli reset
assert_file "$TEST_ROOT/tc/wlan0" pfifo_fast 'qdisc original restored'
run_cli apply
MOCK_TC_SHOW_FAIL=1
run_cli reset
assert_eq 1 "$LAST_RC" 'qdisc read failure makes reset fail'
assert_eq 1 "$(if [ -f "$TEST_ROOT/state/qdisc/wlan0.state" ]; then echo 1; else echo 0; fi)" 'qdisc backup retained on read failure'
MOCK_TC_SHOW_FAIL=0
run_cli reset
assert_file "$TEST_ROOT/tc/wlan0" pfifo_fast 'qdisc restores after read failure clears'
printf 'mq\n' >"$TEST_ROOT/tc/wlan0"
run_cli apply
assert_file "$TEST_ROOT/tc/wlan0" mq 'mq root is preserved'

printf '\n%s checks, %s failures\n' "$CHECKS" "$FAILURES"
if [ "$FAILURES" = "0" ]; then
  rm -rf "$TEST_ROOT"
  echo 'PASS: all mock integration tests passed'
  exit 0
fi
echo "Mock files retained at $TEST_ROOT" >&2
exit 1
