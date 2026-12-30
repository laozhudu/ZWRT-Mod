# SPDX-License-Identifier: GPL-2.0-only

# Run in a subshell. -t isolates our writes but still reads the default
# delta directory, so never fold a pending edit into a migration.
zte_pon_uci_saved() {
	local pkg changes

	for pkg in "$@"; do
		[ -f "/etc/config/$pkg" ] || continue
		changes="$(command uci -q changes "$pkg")" || return 1
		if [ -n "$changes" ]; then
			logger -t zte-pon "Deferring migration with unsaved $pkg changes"
			return 1
		fi
	done
}

zte_pon_uci_stage() {
	zte_pon_uci_saved "$@" || return 1
	stage="$(mktemp -d /tmp/zte-pon-uci.XXXXXX)" || return 1
	trap 'rm -f "$stage/pon" "$stage/network" "$stage/system"; rmdir "$stage"' EXIT
	uci() { command uci -t "$stage" "$@"; }
}

# Recheck the sources and then the destination just before committing.
zte_pon_uci_commit() {
	local dest="$1"
	shift
	zte_pon_uci_saved "$@" "$dest" && uci -q commit "$dest"
}

# Match zte_parse_mac_str(): trim only the ends and require six complete
# hex octets with one consistent separator (or no separator).
zte_pon_mac_normalize() {
	local raw="$1" hex

	raw="${raw#"${raw%%[![:space:]]*}"}"
	raw="${raw%"${raw##*[![:space:]]}"}"
	case "$raw" in
		??:??:??:??:??:??|??-??-??-??-??-??|????????????) ;;
		*) return 1 ;;
	esac
	hex="$(printf '%s' "$raw" | tr -d ':-' | tr 'a-f' 'A-F')"
	case "$hex" in
		*[!0-9A-F]*|000000000000) return 1 ;;
		?[02468ACE]??????????) ;;
		*) return 1 ;;
	esac
	printf '%s\n' "$hex" | sed 's/../&:/g;s/:$//'
}

# A malformed placeholder is not an I/O error. Keep looking for a valid
# fallback, and never copy the placeholder to network or log its value.
zte_pon_legacy_mac() {
	local sec key raw
	if [ "$#" = 0 ]; then
		# As in uci_cfg.c, zte-pon fills only a missing MAC from pon.
		set -- pon.main pon.omci pon.oam pon.line0 pon.line0_omci pon.line0_oam zte-pon.pon
	fi
	for sec in "$@"; do
		[ -f "/etc/config/${sec%%.*}" ] || continue
		uci -q get "$sec" >/dev/null || continue
		for key in macaddr pon_mac; do
			raw="$(uci -q get "$sec.$key" || true)"
			[ -n "$raw" ] || continue
			zte_pon_mac_normalize "$raw" && return 0
			logger -t zte-pon "Ignoring invalid legacy $sec.$key" >&2
		done
	done
	return 0
}

# zte_uci_read_netdev_mac() also accepts an enabled bare interface.
# Creating a device override in that case would change its MAC on reboot.
zte_pon_iface_mac() {
	local dev="$1" sec name proto disabled auto raw
	shift
	for sec in "$@"; do
		raw="$(uci -q get "$sec.macaddr" || true)"
		[ -n "$raw" ] || continue
		name="$(uci -q get "$sec.device" || true)"
		[ -n "$name" ] || name="$(uci -q get "$sec.ifname" || true)"
		[ "${name%%[[:space:]]*}" = "$dev" ] || continue
		proto="$(uci -q get "$sec.proto" || true)"
		case "$proto" in ''|none) continue ;; esac
		disabled="$(uci -q get "$sec.disabled" | tr 'A-Z' 'a-z')"
		auto="$(uci -q get "$sec.auto" | tr 'A-Z' 'a-z')"
		case "$disabled" in 1|true|yes|on) continue ;; esac
		case "$auto" in 0|false|no|off) continue ;; esac
		zte_pon_mac_normalize "$raw" >/dev/null && return 0
	done
	return 1
}

# Only retire the old value after a durable device or interface address
# exists. An invalid but explicitly set device address belongs to the user.
zte_pon_store_mac() {
	local dev="$1" mac="$2" network sec target="" current=""

	zte_pon_mac_result=existing
	zte_pon_uci_saved network || return 1
	network="$(uci -q show network)" || return 1
	for sec in $(printf '%s\n' "$network" | sed -n 's/^\(network\.[^.=]*\)=device$/\1/p'); do
		[ "$(uci -q get "$sec.name")" = "$dev" ] && target="$sec"
	done
	if [ -n "$target" ]; then
		current="$(uci -q get "$target.macaddr" || true)"
	fi
	if zte_pon_mac_normalize "$current" >/dev/null || \
	   zte_pon_iface_mac "$dev" $(printf '%s\n' "$network" | sed -n 's/^\(network\.[^.=]*\)=interface$/\1/p'); then
		# show/get also see drafts added after our initial check.
		zte_pon_uci_saved pon zte-pon network || return 1
		return 0
	fi
	if [ -n "$current" ]; then
		logger -t zte-pon "Keeping legacy MAC fallback for invalid network device address"
		zte_pon_mac_result=deferred
		return 0
	fi
	if [ -z "$target" ]; then
		sec="$(uci -q add network device)" || return 1
		[ -n "$sec" ] || return 1
		target="network.$sec"
		uci -q set "$target.name=$dev" || return 1
	fi
	uci -q set "$target.macaddr=$mac" || return 1
	zte_pon_uci_commit network pon zte-pon || return 1
	zte_pon_mac_result=updated
}

zte_pon_remove_mac() {
	local key
	for key in pon.main.macaddr pon.main.pon_mac; do
		uci -q get "$key" >/dev/null || continue
		zte_pon_uci_saved pon zte-pon network || return 1
		uci -q delete "$key" || return 1
	done
	return 0
}
