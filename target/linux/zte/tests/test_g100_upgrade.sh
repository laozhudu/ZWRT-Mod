#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Exercise the G100 image checks with synthetic partition metadata. No flash I/O.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/sys/mtd7" "$T/sys/mtd8" "$T/dev"
for i in 7 8; do
	ln -s /dev/null "$T/dev/mtd$i"
	echo 0x400 > "$T/sys/mtd$i/flags"
done
sed -e 's|/sys/class/mtd/|$T/sys/|g' -e 's|/proc/mtd|$T/mtd|g' \
	-e 's|/dev/mtd|$T/dev/mtd|g' \
	-e 's|/lib/functions/zte_uboot_env.sh|$here/../base-files/lib/functions/zte_uboot_env.sh|' \
	"$here/../base-files/lib/upgrade/platform.sh" > "$T/platform.sh"
. "$T/platform.sh"

v() { :; }
zte_board_name() { echo "$board"; }
find_mtd_index() {
	case "$1" in
	kernel) echo 7 ;;
	ubi) echo 8 ;;
	esac
}
fw_printenv() {
	[ "$1" = -n ] || exit 2
	case "$2" in
	bootcmd) echo "$boot" ;;
	zwrt_perm) echo '## Error: "zwrt_perm" not defined' >&2; return 1 ;;
	*) exit 2 ;;
	esac
}
identify_if_gzip() { :; }
identify() { echo tar; }
identify_tar() {
	case "$3" in
	*/root) echo squashfs ;;
	*/kernel) echo fit ;;
	esac
}
nand_do_platform_check() { :; }
# Only check routing and geometry for the write phase. Replace both writers.
zte_g100_do_upgrade() { zte_g100_check_layout; }
nand_do_upgrade() { exit 3; }

layout() {
	echo 16777216 > "$T/sys/mtd7/size"
	echo "$1" > "$T/sys/mtd7/offset"
	echo "$2" > "$T/sys/mtd8/size"
	echo "$3" > "$T/sys/mtd8/offset"
	printf 'mtd7: 01000000 00040000 "kernel"\nmtd8: %08x 00040000 "ubi"\n' "$2" > "$T/mtd"
}
check() {
	rc=0
	"$1" "$T/image" || rc=$?
	if [ "$rc" != "$2" ]; then
		echo "$board $1 expected $2, got $rc" >&2
		exit 1
	fi
}
reject_layout() {
	check platform_check_image 74
	check platform_do_upgrade 1
}
boot='run zwrt_load_k zwrt_boot'
board=zte,g100s-17n3
dir=sysupgrade-zte_g100s-17n3
mkdir "$T/$dir"
echo kernel > "$T/$dir/kernel"
echo root > "$T/$dir/root"
tar -C "$T" -cf "$T/image" "$dir"
layout 29360128 486539264 46137344
check platform_check_image 0
check platform_do_upgrade 0
boot='run zwrt_arm1'
check platform_check_image 1
board=zte,g100p-17n3-256m
reject_layout
board=zte,g100s-17n3
layout 24117248 223346688 40894464
reject_layout
layout 29360128 486539264 46137345
reject_layout
layout 29360128 486539264 46137344
echo 0x0 > "$T/sys/mtd8/flags"
reject_layout
echo 0x400 > "$T/sys/mtd8/flags"
rm "$T/sys/mtd7/offset"
reject_layout
echo 'PASS G100 board, geometry, write protection and rescue environment checks'
