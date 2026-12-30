#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Run the real UCI CLI inside disposable namespaces. UCI_BIN can be a
# native build or a qemu-user wrapper for the target CLI.
set -eu
if [ "$#" = 0 ]; then
	pkg="$(cd "$(dirname "$0")"/../.. && pwd)"
	uci_bin=${UCI_BIN:-$(command -v uci)}
	[ -x "$uci_bin" ]
	exec bwrap --unshare-all --die-with-parent --ro-bind / / --dev /dev --proc /proc \
		--tmpfs /sys --tmpfs /etc --tmpfs /tmp --dir /tmp/run --chdir /tmp/run \
		--ro-bind "$pkg" /tmp/zte --setenv UCI_BIN "$uci_bin" \
		-- busybox ash /tmp/zte/zte-pon-tools/tests/test_pon_mac.sh inside
fi
[ "$1" = inside ] && [ "$PWD" = /tmp/run ] && grep -q ' /etc tmpfs ' /proc/mounts || exit 2
p=/tmp/zte/zte-pon-tools/files
mgr=/tmp/zte/luci-app-zte-pon/root/usr/sbin/zte-pon-mgr
mkdir -p /etc/config /tmp/.uci /sys/firmware/devicetree/base/soc/nppt@19000000/pon /sys/class/net/pon
cat > uci <<'EOF'
#!/bin/sh
if [ -n "${draft_uci:-}" ] && [ ! -f /tmp/run/injected ]; then
	case "$*" in
		*"$draft_uci"*)
			"$UCI_BIN" -c /etc/config set "$draft_value" || exit 1
			touch /tmp/run/injected ;;
	esac
fi
if [ -n "${fail_uci:-}" ]; then
	case "$*" in *"$fail_uci"*) exit 1 ;; esac
fi
exec "$UCI_BIN" -c /etc/config "$@"
EOF
printf '#!/bin/sh\necho br_lan_la=02:00:00:00:00:08\n' > ctl
chmod +x uci ctl
export PATH="/tmp/run:$PATH"
fixture() {
	sed -e 's|/lib/functions/zte-pon-module.sh|/tmp/run/zte-pon-module.sh|g' \
	    -e 's|/lib/functions/zte-pon-mac.sh|/tmp/run/zte-pon-mac.sh|g' \
	    -e 's|/sbin/uci|/tmp/run/uci|g;s|/usr/sbin/zte-ponctl|/tmp/run/ctl|g' "$@"
}
fixture "$p/12-zte-pon-mac" > defaults
fixture "$p/zte-pon-module.sh" > zte-pon-module.sh
fixture "$p/zte-pon-mac.sh" > zte-pon-mac.sh
. ./zte-pon-mac.sh
fixture "$p/zte-pond.init" > daemon
sed -n '/^migrate_legacy_pon_mac() (/,/^)/p; /^apply_pon() {/,/^}/p' "$mgr" | fixture > manager
logger() { echo "$*" >> /tmp/run/messages; }
. ./daemon
. ./manager

reset_config() {
	unset fail_uci draft_uci draft_value
	rm -f injected
	rm -f /etc/config/zmesh /etc/config/zte-pon /tmp/.uci/pon /tmp/.uci/network /tmp/.uci/zte-pon /tmp/.uci/system
	printf "config pon 'main'\n option device 'pon'\n option enabled '%s'\n" "${1:-1}" >/etc/config/pon
	printf "config interface 'lan'\n option device 'br-lan'\n" >/etc/config/network
	printf "config system\n option zte_pon_mac_init '1'\n" >/etc/config/system
	:> messages
}
legacy() { printf " option %s '%s'\n" "${2:-macaddr}" "$1" >>/etc/config/pon; }
device() {
	printf "config device 'pondev'\n option name 'pon'\n" >> /etc/config/network
	[ -z "${1:-}" ] || printf " option macaddr '%s'\n" "$1" >> /etc/config/network
}
s10() ( . ./defaults )
mac() { uci -q get 'network.@device[0].macaddr' || :; }
old() { uci -q get pon.main.macaddr || :; }

fail() { echo "FAIL: $*" >&2; exit 1; }
check() { [ "$1" = "$2" ] || fail "$3"; }
reject() { if "$@"; then fail "$1 unexpectedly succeeded"; fi; }
clean() {
	[ -z "$(uci -q changes network)" ] && [ -z "$(uci -q changes pon)" ] || fail "leaked UCI changes"
	[ -z "$(find /tmp -maxdepth 1 -name 'zte-pon-uci.*')" ] || fail "leaked stage"
}
norm=02:AA:BB:CC:DD:EE
saved=02:11:22:33:44:55
for addr in 02AaBbCCDdee 02-aa-bb-cc-dd-ee "  $norm  "; do
	check "$(zte_pon_mac_normalize "$addr")" "$norm" "normalization"
done
for bad in 000000000000 010102030405 ff:ff:ff:ff:ff:ff 02:aa:bb:cc:dd:e \
	   02:aa-bb:cc:dd:ee 02aa:bbccdde 02:aa:bb:cc:dd:ez '02:aa:bb: cc:dd:ee'; do
	reject zte_pon_mac_normalize "$bad"
done

# Exercise actual start/reload decisions up to, but never through, hardware.
pon_require_driver() { echo probe >> calls; }
orchestrate_pon_bringup() { echo "bringup $2" >> calls; return 1; }
pon_mgmt_down() { :; }
sync_npu_pon_initial_mode() { [ "$1" = 0 ] || fail "unexpected TX"; }
pon_optical_quiesce() { echo off >> calls; }
stop() { :; }
for bad in '00:00:00:00:00:00' '01:00:00:00:00:01' '02:XX:BB:CC:DD:EE'; do
	reset_config
	legacy "$bad"; device "$saved"
	s10
	:> calls
	start_service
	reload_service
	check "$(cat calls)" "$(printf 'probe\nbringup 0\nprobe\nbringup 1')" "ON blocked"
	check "$(mac)" "$saved" "changed configured device"
	check "$(old)" "$bad" "placeholder lost"
	grep -q 'Ignoring invalid legacy' messages || fail "no diagnostic"
	if grep -Fq "$bad" messages; then fail "logged address"; fi
	clean
done
reset_config
legacy '02:XX:BB:CC:DD:EE' pon_mac
s10
pon_prepare_config
reject migrate_legacy_pon_mac pon
check "$(mac)" "" "bad fallback copied"
check "$(uci -q get pon.main.pon_mac)" '02:XX:BB:CC:DD:EE' "invalid fallback lost"
clean

# Only MACs prefer the split pon sections to the retired file. The
# existing enabled/mode order still applies to both entry points.
for first in defaults daemon; do
	reset_config
	printf "config pon main\n option device pon\n" >/etc/config/pon
	printf "config pon line0\n option macaddr '%s'\n option mode gpon\n option enabled 1\n" "$norm" >>/etc/config/pon
	printf "config pon pon\n option macaddr '%s'\n option mode xgpon\n option enabled 0\n" "$saved" >/etc/config/zte-pon
	if [ "$first" = defaults ]; then
		s10
		check "$(mac)" "$norm" "S10 took retired MAC first"
	fi
	migrate_legacy_pon_uci
	check "$(mac)" "$norm" "S45 took retired MAC first"
	check "$(uci -q get pon.main.mode)" xgpon "mode priority"
	check "$(uci -q get pon.main.enabled)" 0 "optical priority"
	clean
done
reset_config
legacy "$saved"
printf "config pon omci\n option pon_mac '%s'\n" "$norm" >>/etc/config/pon
check "$(zte_pon_legacy_mac)" "$saved" "main MAC priority"

# The old MAC stays until S45, including retries after a failed PON commit.
reset_config
legacy '02-aa-bb-cc-dd-ee'
s10
check "$(mac)" "$norm" "S10 did not seed netifd"
check "$(old)" '02-aa-bb-cc-dd-ee' "early cleanup"
export fail_uci='commit pon'
reject pon_prepare_config
check "$(old)" '02-aa-bb-cc-dd-ee' "lost on commit failure"
clean
unset fail_uci
pon_prepare_config
check "$(old)" "" "missing S45 cleanup"
cp /etc/config/network saved-network
cp /etc/config/pon saved-pon
s10
pon_prepare_config
cmp /etc/config/network saved-network
cmp /etc/config/pon saved-pon
clean

reset_config
legacy "$norm"; device "$saved"
pon_prepare_config
check "$(mac)" "$saved" "device authority"
check "$(old)" "" "stale option"
reset_config
legacy "$norm"
printf "config interface 'wan'\n option proto 'dhcp'\n option device 'pon'\n option macaddr '%s'\n" "$saved" >> /etc/config/network
s10
pon_prepare_config
check "$(mac)" "" "overrode bare interface"
check "$(uci get network.wan.macaddr)" "$saved" "interface changed"
legacy "$norm"
uci set network.wan.auto=0; uci commit network
migrate_legacy_pon_mac pon
check "$(mac)" "$norm" "inactive interface blocked migration"
check "$(old)" "" "manager did not clean source"
reject migrate_legacy_pon_mac pon
clean

# A failure must not create a partial device, remove the source or
# publish unrelated drafts. Test the three independent entry points.
for task in s10 pon_prepare_config 'migrate_legacy_pon_mac pon'; do
	for err in 'set network.' 'commit network'; do
		reset_config
		legacy "$norm"
		export fail_uci="$err"
		reject $task
		check "$(mac)" "" "$task published failed write"
		check "$(old)" "$norm" "$task discarded legacy field"
		reject uci -q get 'network.@device[0]'
		clean
	done
	reset_config
	legacy "$norm"
	uci set network.lan.pending=1
	cp /etc/config/network before
	reject $task
	cmp /etc/config/network before
	check "$(uci -q changes network)" "network.lan.pending='1'" "$task touched draft"
	check "$(old)" "$norm" "lost legacy field with draft"
done
reset_config 0
legacy "$norm"
export fail_uci='commit network'
:> calls
start_service
reload_service
check "$(cat calls)" "$(printf 'off\noff')" "OFF did not survive migration failure"
check "$(old)" "$norm" "OFF lost MAC"
clean

reset_config
legacy '00:00:00:00:00:00'
printf "config pon 'line0'\n option pon_mac '02aabbccddee'\n option mode 'gpon'\n" >>/etc/config/pon
device invalid
pon_prepare_config
check "$(mac)" invalid "overrode explicit user setting"
check "$(old)" "$norm" "lost split fallback"
check "$(uci get pon.main.mode)" gpon "lost split settings"
clean
# Keep br-lan initialization and the success flag together on a fresh boot.
reset_config
printf "config system\n" >/etc/config/system
printf "config global 'global'\n option tp_al_mac '02:02:03:04:05:aA'\n" >/etc/config/zmesh
export fail_uci='commit network'
reject s10
reject uci -q get 'system.@system[0].zte_pon_mac_init'
clean
unset fail_uci
s10
check "$(mac)" '02:02:03:04:05:aa' "mesh identity"
check "$(uci get 'system.@system[0].zte_pon_mac_init')" 1 "missing initialization flag"
uci set "network.@device[0].macaddr=$saved"; uci commit network
s10
check "$(mac)" "$saved" "custom br-lan changed"

# Inject a draft during a write or while reading an apparently configured
# MAC. No branch may use that value to retire the only saved address.
for at in 'set network.' 'show network' 'get network.pondev.macaddr' 'get network.wan.macaddr' 'delete pon.main.macaddr'; do
	reset_config
	legacy "$norm"
	export draft_uci="$at" draft_value=network.lan.pending=1
	case "$at" in
		'show network'|'get network.pondev.macaddr')
			device
			draft_value="network.pondev.macaddr=$saved" ;;
		'get network.wan.macaddr')
			printf "config interface wan\n option proto dhcp\n option device pon\n" >>/etc/config/network
			draft_value="network.wan.macaddr=$saved" ;;
		'delete pon.main.macaddr') device "$saved" ;;
	esac
	cp /etc/config/network before
	reject pon_prepare_config
	[ -f injected ] || fail "missing draft at $at"
	cmp /etc/config/network before
	check "$(uci get "${draft_value%%=*}")" "${draft_value#*=}" "missing draft at $at"
	check "$(old)" "$norm" "lost MAC at $at"
done
for at in 'get network.pondev.macaddr' 'delete pon.main.macaddr' 'commit pon'; do
	reset_config
	legacy "$norm"
	device "$saved"
	printf "config pon pon\n option mode xgpon\n" >/etc/config/zte-pon
	cp /etc/config/zte-pon before
	export draft_uci="$at" draft_value=zte-pon.pon.mode=epon
	reject migrate_legacy_pon_uci
	[ -f injected ] || fail "missing retired draft at $at"
	cmp /etc/config/zte-pon before
	check "$(uci get zte-pon.pon.mode)" epon "retired draft lost"
	[ "$at" = 'commit pon' ] || check "$(old)" "$norm" "premature cleanup at $at"
done

# Manager must also distinguish no work from an actual failed migration.
run_mgr() (
	set -efu
	FACTORY_CACHE=/tmp/run/ctl
	acquire_mgr_lock() { :; }
	sync() { :; }
	ip() { :; }
	wait_for_driver() { echo wait >> calls; return 1; }
	sync_npu_pon_initial_mode() { check "$2" 0 "manager OFF"; echo off >> calls; }
	apply_pon apply 0
)
reset_config
legacy "$norm"
export fail_uci='commit network'
:> calls
reject run_mgr 2>err
grep -q "Could not persist migrated PON MAC" err || fail "no manager failure"
[ ! -s calls ] || fail "manager probed on error"
reset_config 0
legacy "$norm"
export fail_uci='commit network'
run_mgr
check "$(cat calls)" off "manager ignored OFF"
clean

# A newer LuCI package may precede the tools update. Without a legacy
# field, a missing migration helper must not block normal driver startup.
mv zte-pon-mac.sh helper
reset_config
:> calls
reject run_mgr 2>err
check "$(cat calls)" wait "r64 without legacy MAC blocked"
legacy "$norm" pon_mac
:> calls
reject run_mgr 2>err
[ ! -s calls ] || fail "migrated without helper"
check "$(uci get pon.main.pon_mac)" "$norm" "r64 lost legacy MAC"
grep -q 'zte-pon-tools 3.0-r65' messages || fail "missing upgrade diagnostic"
mv helper zte-pon-mac.sh
echo "PASS: PON MAC validation, authority, S10/S45/LuCI, retries, drafts and OFF"
