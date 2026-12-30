#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Exercise preinit and runtime loading without accessing host devices.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
nnp="$here/../../../kernel/nnp"
pon="$here/../files"
mgr="$here/../../luci-app-zte-pon/root/usr/sbin/zte-pon-mgr"
r="$(mktemp -d)"
trap 'rm -rf "$r"' EXIT
mkdir -p "$r/etc/modules.d" "$r/etc/config" "$r/tmp" "$r/sys/module" "$r/dev"
mod="$r/etc/modules.d/30-nnp"
legacy="$r/etc/modules.d/32-zte-npu-pon"
dt="$r/sys/firmware/devicetree/base/soc/ethernet@19000000/pon"
base="nnp defer_fw=1 hw_flow_offload=0"
printf '%s initial_mode=6 disable_tx=0\n' "$base" > "$mod"
echo npu-pon > "$legacy"
cat > "$r/uci" <<'EOF'
#!/bin/sh
if [ "$1" = -t ]; then
	case "$4:$5" in
		get:pon.main|get:zte-pon.pon) echo pon ;;
		get:pon.main.device) echo pon0 ;;
		get:zte-pon.pon.enabled) echo 0 ;;
		set:pon.main.enabled=0) echo 0 > "$2/pon" ;;
		commit:pon)
			[ -f "$config/zte-pon" ] && [ "$commit_ok" = 1 ] || exit 1
			cp "$2/pon" "$config/saved" ;;
		*) exit 1 ;;
	esac
	exit $?
fi
case "$3" in
	pon.main.enabled) echo "$master" ;;
	zte-pon.pon.enabled) echo "$legacy_master" ;;
	pon.line0.enabled) echo "$split_master" ;;
	pon.main.mode) echo "$mode_main" ;;
	zte-pon.pon.mode) echo "$mode_legacy" ;;
	pon.line0.mode) echo "$mode_split" ;;
	pon.main.mode=*) echo "$3" >> "$mode_writes" ;;
esac
EOF
chmod +x "$r/uci"
export master=OFF legacy_master= split_master=

fixture() {
	sed -e 's|/lib/functions/zte-pon-mac.sh|"$r/mac.sh"|g' \
	    -e 's|/lib/functions/zte-pon-module.sh|"$r/module.sh"|g' \
	    -e 's|/etc/|$r/etc/|g;s|/sys/|$r/sys/|g;s|/proc/|$r/proc/|g' \
	    -e 's|-c /dev/zte-pon|-f "$r/dev/zte-pon"|g;s|/dev/kmsg|$r/kmsg|g' \
	    -e 's|/sbin/kmodloader|fake_loader|g;s|/usr/sbin/zte-ponctl|fake_ctl|g' \
	    -e 's|/sbin/uci|$r/uci|g;s|/tmp/zte-pon|$r/tmp/zte-pon|g' "$@"
}
fixture "$pon/zte-pon-module.sh" > "$r/module.sh"
fixture "$pon/zte-pon-mac.sh" > "$r/mac.sh"
fixture "$nnp/files/09_nnp_network" "$pon/85_zte_pon_optical_gate" > "$r/boot.sh"
sed -n '/^pon_prepare_config() {/,/^}/p; /^pon_require_driver() {/,/^}/p; /^start_service() {/,/^}/p; /^reload_service() {/,/^}/p' \
	"$pon/zte-pond.init" | fixture > "$r/init.sh"
sed -n '/^pon_master_enabled() {/,/^}/p; /^wait_for_driver() {/,/^}/p' "$mgr" | fixture > "$r/mgr.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
check() { [ "$1" = "$2" ] || fail "$3: '$1', expected '$2'"; }
boot_hook_add() { echo "$1 $2" >> "$r/hooks"; }
modprobe() { check "$*" nnp "Ethernet modprobe"; mkdir -p "$r/sys/module/nnp"; }
mount() { [ "$bind" = ok ] && [ "$1 $2" = "-o bind" ] && cp "$3" "$4"; }
fake_ctl() { check "$1" stop "optical stop"; touch "$r/stopped"; [ "$stop_ok" = 1 ]; }
fake_loader() {
	case "$1" in "$r"/tmp/zte-pon.*/);; *) fail "unexpected loader path $1";; esac
	set +f
	set -- "$1"*
	[ "$#" = 1 ] && [ -f "$1" ] || fail "loader expected one file"
	cat "$1" >> "$r/loads"
	[ "$load" != skip ] || return 0
	if [ "$load" = retry ] && [ "$(wc -l < "$r/loads")" = 1 ]; then return 0; fi
	read -r name args < "$1"
	[ "$name" = npu-pon ] && name=npu_pon
	mkdir -p "$r/sys/module/$name/parameters"
	case "$args" in *disable_tx=1) tx=Y;; *) tx=N;; esac
	echo "$tx" > "$r/sys/module/$name/parameters/disable_tx"
	if [ "$load" != pending ]; then touch "$r/dev/zte-pon"; fi
}
ip() { [ -f "$r/address" ] && echo "    inet $pi_ip/24"; }
preinit_ip() { [ -d "$r/sys/class/net/lan1" ] && echo set >> "$r/address"; }
sleep() {
	case "$delay" in
		lan) mkdir -p "$r/sys/class/net/lan1" ;;
		pon) touch "$r/dev/zte-pon" ;;
	esac
}
has_pon_hardware() { return 0; }
migrate_legacy_pon_uci() { :; }
find_pon_netdev() { echo pon0; }
orchestrate_pon_bringup() { echo "$*" > "$r/bringup"; return 1; }
logger() { :; }
reset_driver() {
	rm -rf "$r/sys/module/nnp" "$r/sys/module/npu_pon"
	rm -f "$r/loads" "$r/dev/zte-pon" "$r/stopped" "$r/bringup"
	delay=none load=ready stop_ok=1 bind=ok
}
. "$r/boot.sh"
. "$r/init.sh"
. "$r/mgr.sh"
grep -Fq '$(call AutoLoad,30,nnp)' "$nnp/Makefile" || fail "NNP boot autoload"
for hook in preinit_main initramfs; do
	grep -qx "$hook zte_pon_optical_preinit" "$r/hooks" || fail "missing $hook gate"
done
grep -qx 'failsafe nnp_failsafe_network' "$r/hooks" || fail "missing failsafe hook"

reset_driver
mkdir -p "$dt"
nnp_preinit_network
[ ! -d "$r/sys/module/nnp" ] || fail "PON loaded before overlay"
zte_pon_optical_preinit
check "$(cat "$mod")" "$base initial_mode=6 disable_tx=0" "first boot"
# ROM plus an old /etc/config/zte-pon may be all a sysupgrade restores.
cp "$pon/pon.config" "$r/etc/config/pon"
if grep -Eq '^[[:space:]]*option[[:space:]]+enabled[[:space:]]' "$r/etc/config/pon"; then
	fail "ROM must not override the legacy master switch"
fi
master=
zte_pon_optical_preinit
check "$(cat "$mod")" "$base initial_mode=6 disable_tx=0" "ROM default on"
touch "$r/etc/config/zte-pon"
legacy_master=0
zte_pon_optical_preinit
check "$(cat "$mod")" "$base initial_mode=6 disable_tx=1" "ROM with retained legacy OFF"
(
	# S10 on dual-BoB boards must leave an existing mode for S45.
	export ZTE_PON_DT_DIR="$dt" mode_writes="$r/mode-writes"
	touch "$dt/zte,gpon-i2c"
	fixture "$pon/13-zte-pon-mode-default" > "$r/default.sh"
	export mode_main= mode_legacy= mode_split=
	( . "$r/default.sh" )
	check "$(cat "$mode_writes")" pon.main.mode=gpon "factory dual-BoB"
	rm "$mode_writes"
	mode_legacy=xgpon
	( . "$r/default.sh" )
	mode_legacy= mode_split=xgpon
	( . "$r/default.sh" )
	mode_main=epon
	( . "$r/default.sh" )
	[ ! -e "$mode_writes" ] || fail "overrode retained PON mode"
	rm "$dt/zte,gpon-i2c"
	migrate_legacy_pon_uci() { return 1; }
	pon_prepare_config || fail "skipped OFF after failed migration"
	master=1
	if pon_prepare_config; then fail "started partially migrated ON"; fi
)
master=1
zte_pon_optical_preinit
check "$(cat "$mod")" "$base initial_mode=6 disable_tx=0" "explicit ON overrides legacy OFF"
(
	# Exercise the actual migrator against isolated files and a failed
	# commit. The legacy file must still exist at the successful retry.
	export PATH="$r:$PATH" config="$r/etc/config" commit_ok=0
	sed -n '/^migrate_legacy_pon_uci() (/,/^)/p' "$pon/zte-pond.init" | fixture > "$r/migrate.sh"
	. "$r/migrate.sh"
	if migrate_legacy_pon_uci; then fail "migration ignored commit failure"; fi
	[ -f "$config/zte-pon" ] || fail "removed legacy config on failure"
	[ -z "$(ls -A "$r/tmp")" ] || fail "leaked migration state"
	commit_ok=1
	migrate_legacy_pon_uci
	check "$(cat "$config/saved")" 0 "migrated legacy OFF"
	[ ! -e "$config/zte-pon" ] || fail "did not retire migrated config"
)
master=OFF
zte_pon_optical_preinit
check "$(cat "$mod")" "$base initial_mode=6 disable_tx=1" "retained OFF"
[ ! -f "$r/loads" ] || fail "eager probe"
master=1
zte_pon_optical_preinit
check "$(cat "$mod")" "$base initial_mode=6 disable_tx=0" "enabled boot"
touch "$r/etc/config/zte-pon"
master= legacy_master=disabled split_master=1
zte_pon_optical_preinit
check "$(cat "$mod")" "$base initial_mode=6 disable_tx=1" "legacy master before split"
legacy_master=1 split_master=0
zte_pon_optical_preinit
check "$(cat "$mod")" "$base initial_mode=6 disable_tx=0" "legacy override"
rm "$r/etc/config/zte-pon"
zte_pon_optical_preinit
check "$(cat "$mod")" "$base initial_mode=6 disable_tx=1" "split OFF before migration"
master=1
zte_pon_optical_preinit
check "$(cat "$mod")" "$base initial_mode=6 disable_tx=0" "current over split"
check "$(cat "$legacy")" npu-pon "NNP preferred"
master=OFF
(
	zte_pon_optical_write() { return 1; }
	zte_pon_optical_preinit
	check "$(cat "$mod")" "$base initial_mode=6 disable_tx=1" "read-only override"
	bind=fail
	load=skip
	if zte_pon_optical_preinit; then fail "silent insertion failure"; fi
	check "$(wc -l < "$r/loads")" 2 "bounded failure"
	rm "$r/loads"
	load=retry
	zte_pon_optical_preinit
	check "$(wc -l < "$r/loads")" 2 "successful retry"
	check "$(tail -n 1 "$r/loads")" "$base initial_mode=6 disable_tx=1" "read-only fallback"
) 2>"$r/log"
grep -q 'cannot apply disable_tx=1' "$r/log" || fail "missing gate warning"
rm -f "$r/stopped"
zte_pon_optical_preinit
[ -f "$r/stopped" ] || fail "stop loaded PON"
stop_ok=0
if zte_pon_optical_preinit 2>"$r/log"; then fail "ignored STOP failure"; fi

reset_driver
mkdir -p "$r/sys/module/nnp/parameters"
echo N > "$r/sys/module/nnp/parameters/disable_tx"
if zte_pon_optical_preinit 2>"$r/log"; then fail "unverified early OFF"; fi
echo Y > "$r/sys/module/nnp/parameters/disable_tx"
zte_pon_optical_preinit
[ ! -e "$r/loads" ] || fail "reinserted loaded module"

reset_driver
pi_ifname=lan1 pi_ip=192.0.2.1 delay=lan
nnp_failsafe_network
check "$(cat "$r/loads")" "$base initial_mode=6 disable_tx=1" "failsafe probe"
check "$(cat "$r/address")" set "late LAN"
reset_driver
rmdir "$dt"
nnp_preinit_network
[ -d "$r/sys/module/nnp" ] || fail "Ethernet early load"
nnp_failsafe_network
check "$(cat "$r/address")" set "existing IP not duplicated"
rm -f "$r/address"
nnp_failsafe_network
check "$(cat "$r/address")" set "link present but IP missing"

reset_driver
(
	pon_mgmt_down() { :; }
	sync_npu_pon_initial_mode() { check "$1" 0 "off service mode"; }
	pon_optical_quiesce() { check "$1" pon0 "off netdev"; }
	stop() { :; }
	start_service
	reload_service
	[ ! -e "$r/loads" ] && [ ! -e "$r/bringup" ] || fail "off service probed driver"
)
master=1 load=pending
if start_service; then fail "missing driver node"; fi
[ ! -e "$r/bringup" ] || fail "bringup before driver"
delay=pon
reload_service
check "$(cat "$r/bringup")" "pon0 1" "reload after delayed driver"
start_service
check "$(cat "$r/bringup")" "pon0 0" "start"
set -f
wait_for_driver
check "$(cat "$r/loads")" "$base initial_mode=6 disable_tx=0" "load once for all callers"
reset_driver
master=OFF
wait_for_driver
check "$(cat "$r/loads")" "$base initial_mode=6 disable_tx=1" "LuCI disabled"
stop_ok=0
if wait_for_driver; then fail "LuCI ignored STOP failure"; fi
reset_driver
master=1 load=pending
if wait_for_driver; then fail "LuCI missing driver"; fi
reset_driver
rm -f "$mod"
reload_service
check "$(cat "$r/loads")" "npu-pon disable_tx=0" "legacy reload"
rm "$legacy"
master=OFF
zte_pon_optical_preinit
[ -f "$r/stopped" ] || fail "loaded PON without autoload file"
reset_driver
if wait_for_driver; then fail "LuCI missing driver and autoload file"; fi
[ -z "$(ls -A "$r/tmp")" ] || fail "temporary loader files left behind"
echo "PASS: NNP preinit, failsafe, read-only fallback, daemon reload and LuCI driver readiness"
