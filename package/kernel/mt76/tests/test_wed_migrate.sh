#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Run with sh package/kernel/mt76/tests/test_wed_migrate.sh.
set -eu

hook="$(dirname "$0")/../files/83_mt76_wed"
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/modules.d"

boot_hook_add() {
	[ "$1" = preinit_main ] && [ "$2" = mt76_migrate_wed ]
	added=$((added+1))
}
added=0
INITRAMFS=1
. "$hook"
[ "$added" = 0 ]
INITRAMFS=0
. "$hook"
[ "$added" = 1 ]

check() {
	printf '%s\n' "$1" > "$file"
	printf '%s\n' "$2" > "$tmp/expect"
	chmod 600 "$file"
	mt76_migrate_wed_option "$mod" "$tmp"
	cmp "$file" "$tmp/expect"
	[ "$(stat -c %a "$file")" = 600 ]
	before=$(stat -c %i "$file")
	mt76_migrate_wed_option "$mod" "$tmp"
	[ "$(stat -c %i "$file")" = "$before" ]
	cmp "$file" "$tmp/expect"
}

for mod in mt7915e mt7996e; do
	file="$tmp/modules.d/$mod"
	owner="$tmp/zmesh-woe-off.$mod"
	ui="luci-app-zmesh wrote zte_woe_en=0 in /etc/modules.d/$mod"

	mt76_migrate_wed_option "$mod" "$tmp"
	[ ! -e "$file" ]
	check "$mod wed_enable=Y" "$mod wed_enable=Y"
	check "$mod" "$mod"

	for old in 0 N n no off; do
		check "$mod debug=1 zte_woe_en=$old opt=3" "$mod debug=1 wed_enable=N opt=3"
		[ ! -e "$owner" ]
	done
	for old in 1 Y y yes on; do
		check "$mod zte_woe_en=$old" "$mod wed_enable=Y"
	done

	# A legacy LuCI choice stays editable. An explicit WED choice does not.
	echo "$ui" > "$owner"
	check "$mod zte_woe_en=0" "$mod wed_enable=N"
	[ "$(cat "$owner")" = "$ui" ]
	check "$mod wed_enable=N zte_woe_en=1" "$mod wed_enable=N"
	[ ! -e "$owner" ]
	echo "$ui" > "$owner"
	check "$mod zte_woe_en=0 wed_enable=0" "$mod wed_enable=0"
	[ ! -e "$owner" ]
	echo "$ui" > "$owner"
	check "$mod zte_woe_en=off" "$mod wed_enable=N"
	[ ! -e "$owner" ]
	echo "$ui" > "$owner"
	check "$mod zte-woe-en=0" "$mod wed_enable=N"
	[ ! -e "$owner" ]
	check "$mod wed-enable=N zte_woe_en=1" "$mod wed-enable=N"
	check "$mod zte_woe-en=1 wed_enable=off" "$mod wed_enable=off"
	check "$mod zte-woe_en=1" "$mod wed_enable=Y"
	echo "manual" > "$owner"
	check "$mod zte_woe_en=0 wed_enable=Y" "$mod wed_enable=Y"
	[ "$(cat "$owner")" = manual ]

	prefix="# $mod zte_woe_en=N
other zte_woe_en=1
$mod backup_zte_woe_en=1"
	check "$prefix zte_woe_en=0 # wed_enable=Y" "$prefix wed_enable=N # wed_enable=Y"

	echo "$ui" > "$owner"
	for opts in 'zte_woe_en=unknown' 'zte_woe_en=1 zte_woe_en=0' \
		'zte_woe_en=0 wed_enable=Y wed-enable=N' 'zte_woe_en=1 zte-woe-en=0' \
		'zte_woe_en=0 wed_enable' 'zte_woe_en zte_woe_en=1' \
		'zte_woe_en=0 wed_enable=' 'zte_woe_en=0 wed_enable=Y wed_enable=N' \
		"zte_woe_en=0
$mod wed_enable=Y"; do
		echo "$mod $opts" > "$file"
		! mt76_migrate_wed_option "$mod" "$tmp" || exit 1
		[ "$(cat "$file")" = "$mod $opts" ]
		[ "$(cat "$owner")" = "$ui" ]
	done
	(
		echo "$mod zte_woe_en=0" > "$file"
		sed() { return 1; }
		! mt76_migrate_wed_option "$mod" "$tmp" || exit 1
		[ "$(cat "$file")" = "$mod zte_woe_en=0" ]
		set -- "$tmp"/.mt76-wed.*
		[ ! -e "$1" ]
	)
	rm "$file"
	echo "$mod zte_woe_en=0" > "$tmp/elsewhere"
	ln -s "$tmp/elsewhere" "$file"
	mt76_migrate_wed_option "$mod" "$tmp"
	[ -L "$file" ] && [ "$(cat "$file")" = "$mod zte_woe_en=0" ] || exit 1
	echo "PASS $mod WED migration"
done
