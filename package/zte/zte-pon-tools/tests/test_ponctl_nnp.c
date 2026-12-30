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

int main(int argc, char **argv)
{
	struct pon_aux_bob aux;
	struct pon_sysfs_extra ex;
	char nnp[] = "driver: nnp\nserdes_seq: gpon\nsn_burst_tx: 18\nirq_cnt: 123456\n";
	char old[] = "serdes_sequence=probe-idle\nsn_burst_tx_cnt=7\nirq_cnt=0\n";

	assert(argc == 2);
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
