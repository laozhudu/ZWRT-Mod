// SPDX-License-Identifier: GPL-2.0-only
/* Test driver selection and optional status fields without touching hardware. */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "zte_pond.h"

static const char *driver;
static char *pon_status;

static FILE *test_fopen(const char *path, const char *mode)
{
	if (!strcmp(path, "/sys/class/net/pon/device/pon_status"))
		return fmemopen(pon_status, strlen(pon_status), mode);
	return fopen(path, mode);
}

static ssize_t test_readlink(const char *path, char *buf, size_t size)
{
	int n;

	assert(strstr(path, "/sys/class/net/") == path);
	assert(strstr(path, "/device/driver"));
	if (!driver)
		return -1;
	n = snprintf(buf, size, "../../../bus/platform/drivers/%s", driver);
	assert(n >= 0 && (size_t)n < size);
	return n;
}

#define zte_has_dual_bob_optics() true
#define readlink test_readlink
#define fopen test_fopen
#define main test_ponctl_main
#include "../src/ponctl.c"
#undef main
#undef readlink
#undef fopen
#undef zte_has_dual_bob_optics

static void check_aux(const char *path, const char *text, int synced)
{
	struct pon_aux_bob aux;
	FILE *fp = fopen(path, "w");

	assert(fp && fputs(text, fp) >= 0 && fclose(fp) == 0);
	load_aux_bob(&aux);
	assert(aux.dual_bob && aux.readable && aux.tx_synced == synced);
}

static void check_kernel_datapath(void)
{
	struct zte_pon_diag_snap snap = { .version = ZTE_PON_DIAG_SNAP_VERSION };
	struct zte_strbuf sb;

	sb_init(&sb, 256);
	assert(format_kernel_datapath_json(&sb, &snap, false));
	assert(strstr(sb.buf, "\"count\":0,\"candidates\":[]"));
	sb_free(&sb);

	sb_init(&sb, 256);
	snap.version++;
	assert(!format_kernel_datapath_json(&sb, &snap, false));
	snap.version = ZTE_PON_DIAG_SNAP_VERSION;
	snap.flow_count = ZTE_PON_MAX_FLOWS + 1;
	assert(!format_kernel_datapath_json(&sb, &snap, false));
	snap.flow_count = 2;
	assert(!format_kernel_datapath_json(&sb, &snap, true));
	assert(!sb.len);
	snap.flows[0] = (struct zte_pon_diag_flow) {
		.alloc_id = 420, .gem_id = 1100, .tcont_idx = 3,
		.uni_vid = 33, .ani_vid = 61, .vlan_act = ZTE_PON_VLAN_TRANSLATE
	};
	assert(!format_kernel_datapath_json(&sb, &snap, true));
	snap.flows[1] = (struct zte_pon_diag_flow) {
		.gem_id = 4095, .multicast = 1, .tcont_idx = 0xff,
		.uni_vid = ZTE_PON_VLAN_UNTAGGED, .ani_vid = 55
	};
	assert(format_kernel_datapath_json(&sb, &snap, true));
	assert(strstr(sb.buf, "\"service_ready\":true,\"source\":\"kernel\",\"count\":2"));
	assert(strstr(sb.buf, "\"alloc_id\":420,\"gem_id\":1100,\"tcont\":3,\"vlan_id\":33"));
	assert(strstr(sb.buf, "\"gem_id\":4095,\"tcont\":null,\"vlan_id\":55"));
	assert(strstr(sb.buf, "\"pbit_mask\":null,\"multicast\":true"));
	sb_free(&sb);

#ifdef ZTE_PON_DIAG_F_DATAPATH
	sb_init(&sb, 256);
	snap.flags = ZTE_PON_DIAG_F_DATAPATH;
	snap.flow_count = 1;
	memset(snap.flows, 0, sizeof(snap.flows));
	assert(format_kernel_datapath_json(&sb, &snap, true));
	assert(strstr(sb.buf, "\"service_ready\":false,\"source\":\"kernel\",\"count\":1"));
	sb_free(&sb);

	sb_init(&sb, 256);
	snap.flags |= ZTE_PON_DIAG_F_SERVICE_READY;
	assert(format_kernel_datapath_json(&sb, &snap, false));
	assert(strstr(sb.buf, "\"service_ready\":true,\"source\":\"kernel\",\"count\":1"));
	sb_free(&sb);
#endif
}

int main(int argc, char **argv)
{
	struct pon_aux_bob aux;
	struct pon_sysfs_extra ex;
	char nnp[] = "driver: nnp\nserdes_seq: gpon\nsn_burst_tx: 18\nirq_cnt: 123456\n";
	char old[] = "serdes_sequence=probe-idle\nsn_burst_tx_cnt=7\nirq_cnt=0\n";

	assert(argc == 2);
	check_kernel_datapath();
	pon_status = nnp;
	load_sysfs_extra("pon", &ex);
	assert(!strcmp(ex.serdes_sequence, "gpon") && ex.sn_burst_tx_cnt == 18 && ex.irq_cnt == 123456);
	pon_status = old;
	load_sysfs_extra("pon", &ex);
	assert(!strcmp(ex.serdes_sequence, "probe-idle") && ex.sn_burst_tx_cnt == 7 && !ex.irq_cnt);

	driver = "nnp";
	assert(is_lan_mac_target("lan1") && is_lan_mac_target("lan15"));
	assert(is_lan_mac_target("fttr0") && is_lan_mac_target("mini-olt"));
	assert(!is_lan_mac_target("pon") && !is_lan_mac_target("eth0"));
	assert(!is_lan_mac_target("lan0") && !is_lan_mac_target("lan16"));
	assert(!is_lan_mac_target("lan1.20") && !is_lan_mac_target("tap0"));
	driver = "zx279133-eth";
	assert(is_lan_mac_target("eth0"));
	driver = "other";
	assert(!is_lan_mac_target("lan1"));
	driver = NULL;
	assert(!is_lan_mac_target("fttr0"));

	assert(setenv("ZTE_PON_DEBUGFS_STATUS", argv[1], 1) == 0);
	load_aux_bob(&aux);
	assert(aux.dual_bob && !aux.readable && aux.tx_synced == -1);
	check_aux(argv[1], "pon_hw=1 mode=0 onu_state=5\nservice_ready=1 laser=1\n", -1);
	check_aux(argv[1], "aux_txp_synced=unknown\n", -1);
	check_aux(argv[1], "aux_txp_synced=1\n", 1);
	check_aux(argv[1], "aux_txp_synced=0\n", 0);
	puts("ponctl NNP status, MAC targets and auxiliary BoB telemetry: ok");
	return 0;
}
