# SPDX-License-Identifier: GPL-2.0-only

# Before S45 migrates UCI, honour a saved setting in the same order as
# migrate_legacy_pon_uci. The ROM defaults for enabled and mode are unset.
zte_pon_boot_option() {
	local key="$1" section value

	for section in pon.main zte-pon.pon pon.omci pon.oam pon.line0 pon.line0_omci pon.line0_oam; do
		[ -f "/etc/config/${section%%.*}" ] || continue
		value="$(/sbin/uci -q get "$section.$key" 2>/dev/null || true)"
		if [ -n "$value" ]; then
			printf '%s\n' "$value"
			return 0
		fi
	done
	return 0
}

zte_pon_optical_is_on() {
	local enabled

	[ -x /sbin/uci ] || return 0
	enabled="$(zte_pon_boot_option enabled)"
	case "$enabled" in
		0|[Ff][Aa][Ll][Ss][Ee]|[Nn][Oo]|[Oo][Ff][Ff]|[Dd][Ii][Ss][Aa][Bb][Ll][Ee][Dd])
			return 1 ;;
		*)
			return 0 ;;
	esac
}

zte_pon_optical_detect_mod() {
	if [ -f /etc/modules.d/30-nnp ]; then
		ZTE_PON_OPTICAL_MOD_FILE=/etc/modules.d/30-nnp
		ZTE_PON_OPTICAL_MOD_NAME=nnp
		ZTE_PON_OPTICAL_MOD_SYS=/sys/module/nnp
	elif [ -f /etc/modules.d/32-zte-npu-pon ]; then
		ZTE_PON_OPTICAL_MOD_FILE=/etc/modules.d/32-zte-npu-pon
		ZTE_PON_OPTICAL_MOD_NAME=npu-pon
		ZTE_PON_OPTICAL_MOD_SYS=/sys/module/npu_pon
	else
		return 1
	fi
	return 0
}

# Preserve unrelated driver options and a previously verified boot mode.
zte_pon_module_line() (
	local line="" arg mode="" opts=""

	set -f
	line="$(head -n 1 "$ZTE_PON_OPTICAL_MOD_FILE" 2>/dev/null)" || return 1
	for arg in $line; do
		case "$arg" in
			nnp|npu-pon|disable_tx=*) ;;
			initial_mode=*[!0-9]*|initial_mode=) ;;
			initial_mode=*) mode=" $arg" ;;
			*) opts="$opts $arg" ;;
		esac
	done
	printf '%s%s%s disable_tx=%s\n' "$ZTE_PON_OPTICAL_MOD_NAME" "$opts" "$mode" "$1"
)

# OpenWrt modprobe ignores trailing options. Give kmodloader only this
# module and its parameters, without replaying the entire modules.d tree.
zte_pon_insert_module() (
	local dir

	dir="$(mktemp -d /tmp/zte-pon.XXXXXX)" || return 1
	trap 'rm -f "$dir/pon"; rmdir "$dir"' EXIT
	zte_pon_module_line "$1" > "$dir/pon" || return 1
	/sbin/kmodloader "$dir/"
)

# $1 is disable_tx. Runtime callers pass a timeout in seconds to require
# the character device as well. kmodloader can exit 0 on insertion failure.
zte_pon_module_load() {
	local disabled="$1" tries="${2:-0}"

	if [ ! -c /dev/zte-pon ]; then
		zte_pon_optical_detect_mod || return 1
		if [ ! -d "$ZTE_PON_OPTICAL_MOD_SYS" ]; then
			zte_pon_insert_module "$disabled" || return 1
			[ -d "$ZTE_PON_OPTICAL_MOD_SYS" ] || [ -c /dev/zte-pon ] || return 1
		fi
	fi
	if [ "$tries" -gt 0 ]; then
		while [ ! -c /dev/zte-pon ] && [ "$tries" -gt 0 ]; do
			sleep 1
			tries=$((tries - 1))
		done
		[ -c /dev/zte-pon ] || return 1
	fi
	[ "$disabled" = 1 ] || return 0

	# The read-only probe parameter cannot tell us whether a live
	# device was re-enabled later. Stop it explicitly if it exists.
	if [ -c /dev/zte-pon ]; then
		/usr/sbin/zte-ponctl stop >/dev/null
	else
		grep -qx '[Yy1]' "$ZTE_PON_OPTICAL_MOD_SYS/parameters/disable_tx"
	fi
}
