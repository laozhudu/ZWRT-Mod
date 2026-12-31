// SPDX-License-Identifier: GPL-2.0-only
/*
 * AS1630 (Kylin630) SLIC SPI probe/inic driver for ZTE G7615AV5 - debug interface.
 *
 * /proc/as1630:
 *   rd <reg>            read 8-bit register   (60 reg 00)
 *   wr <reg> <val>      write 8-bit register  (20 reg val)
 *   rr <addr>           read 32-bit RAM  (indirect through 0x50/0x48..4b/0x60..63)
 *   rw <addr> <val>     write 32-bit RAM
 *   init [sel]          Kylin630 init: Pll2(sel) LoadFw DefaultValue IIR ToneAmp  (sel 0..2, default 1)
 *   setpara <id> <val>  SetParaConfig
 *   getpara <id>        GetParaConfig
 *   api                 read 0x68 (GetApi)
 *   reset               toggle reset-gpios (if DT has it)
 *   clear
 *
 * Protocol/values from decompiled vendor usrline_sai.ko (Ghidra):
 *   - 8-bit access: write cmd 0x60 (read) / 0x20 (write), reg, data; 10 us gaps
 *   - RAM: poll 0x50 while (v>>4)==0xa; addr bytes big-endian 0x48..0x4b;
 *          read: 0x50=0xa8, wait (v>>4)==9, read 0x60..0x63 big-endian, 0x50=0x90
 *          write: data big-endian to 0x60..0x63, 0x50=0xa9, wait (v>>4)!=0xa, 0x50=0x90
 *   - table_default_value (sel*4): byte0=0x5d, byte1=0x2f, byte2=0x0b, byte3=0x0e
 *   - SetParaConfig: wait 0x3c==0xff, write val BE to 0x7c..0x7f, write 0x3c=id
 *   - GetParaConfig: wait 0x3c==0xff, write 0x3c=id|0x80, wait 0x3c==0xff, read 0x7c..0x7f
 *   - LoadFw: 0x54=0; 0x01=2; write 2399 RAM pairs; 0x05=1; read back verify; 0x05=2 on mismatch
 *   - SetDefaultValue: 0x0b=table[sel*4+2]; 0x54=1
 *   - ToneAmp(x): SetParaConfig(0x22, ((x*0x33+0x351e)*x+0x193b6)>>16)
 */

#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/proc_fs.h>
#include <linux/printk.h>
#include <linux/spi/spi.h>
#include <linux/string.h>
#include <linux/uaccess.h>

#include "kylin630_fw.h"

#define AS1630_CMD_READ		0x60
#define AS1630_CMD_WRITE	0x20

static const u8 as1630_default_table[12] = {
	0x18, 0x12, 0xc5, 0x02,
	0x30, 0x12, 0x85, 0x02,
	0x0c, 0x12, 0x25, 0x02,
};

struct as1630 {
	struct spi_device *spi;
	struct gpio_desc *reset;
	struct mutex lock;
	char out[8192];
	size_t out_len;
};

static void as1630_emit(struct as1630 *a, const char *fmt, ...)
{
	va_list ap;
	int n;

	if (a->out_len >= sizeof(a->out) - 1)
		return;
	va_start(ap, fmt);
	n = vscnprintf(a->out + a->out_len, sizeof(a->out) - a->out_len, fmt, ap);
	va_end(ap);
	if (n > 0)
		a->out_len += n;
}

static int as1630_reg_read(struct as1630 *a, u8 reg, u8 *val)
{
	u8 buf[3] = { AS1630_CMD_READ, reg, 0 };
	struct spi_transfer x = { .tx_buf = buf, .rx_buf = buf, .len = sizeof(buf) };
	struct spi_message m;
	int ret;

	/* Single full-duplex transfer: the ZX279133 SSP driver only accepts
	 * one transfer per message, and the read value arrives on MISO in
	 * the 3rd byte while the first two bytes are clocked out. */
	spi_message_init(&m);
	spi_message_add_tail(&x, &m);
	ret = spi_sync(a->spi, &m);
	if (!ret)
		*val = buf[2];
	return ret;
}

static int as1630_reg_write(struct as1630 *a, u8 reg, u8 val)
{
	u8 buf[3] = { AS1630_CMD_WRITE, reg, val };
	struct spi_transfer x = { .tx_buf = buf, .len = sizeof(buf) };
	struct spi_message m;

	spi_message_init(&m);
	spi_message_add_tail(&x, &m);
	return spi_sync(a->spi, &m);
}

/* poll 0x50 until (v >> 4) != 0xa */
static int as1630_wait_idle(struct as1630 *a)
{
	int i;
	u8 v = 0;

	for (i = 0; i < 200; i++) {
		if (as1630_reg_read(a, 0x50, &v))
			return -EIO;
		if ((v >> 4) != 0xa)
			return 0;
		udelay(50);
	}
	return -ETIMEDOUT;
}

/* poll 0x50 until (v >> 4) == want (used with want 9) */
static int as1630_wait_status(struct as1630 *a, u8 want)
{
	int i;
	u8 v = 0;

	for (i = 0; i < 200; i++) {
		if (as1630_reg_read(a, 0x50, &v))
			return -EIO;
		if ((v >> 4) == want)
			return 0;
		udelay(50);
	}
	return -ETIMEDOUT;
}

static int as1630_ram_read(struct as1630 *a, u32 addr, u32 *val)
{
	u8 b[4];
	int i, ret;

	ret = as1630_wait_idle(a);
	if (ret)
		return ret;
	for (i = 0; i < 4; i++)
		if (as1630_reg_write(a, 0x48 + i, (addr >> (24 - 8 * i)) & 0xff))
			return -EIO;
	if (as1630_reg_write(a, 0x50, 0xa8))
		return -EIO;
	ret = as1630_wait_status(a, 0x9);
	if (ret)
		return ret;
	for (i = 0; i < 4; i++)
		if (as1630_reg_read(a, 0x60 + i, &b[i]))
			return -EIO;
	*val = ((u32)b[0] << 24) | ((u32)b[1] << 16) | ((u32)b[2] << 8) | b[3];
	as1630_reg_write(a, 0x50, 0x90);
	return 0;
}

static int as1630_ram_write(struct as1630 *a, u32 addr, u32 val)
{
	u8 b[4];
	int i, ret;

	ret = as1630_wait_idle(a);
	if (ret)
		return ret;
	for (i = 0; i < 4; i++)
		if (as1630_reg_write(a, 0x48 + i, (addr >> (24 - 8 * i)) & 0xff))
			return -EIO;
	for (i = 0; i < 4; i++)
		if (as1630_reg_write(a, 0x60 + i, (val >> (24 - 8 * i)) & 0xff))
			return -EIO;
	if (as1630_reg_write(a, 0x50, 0xa9))
		return -EIO;
	{
		int j;
		u8 v = 0;
		ret = -ETIMEDOUT;
		for (j = 0; j < 200; j++) {
			if (as1630_reg_read(a, 0x50, &v))
				return -EIO;
			if ((v >> 4) != 0xa) {
				ret = 0;
				break;
			}
			udelay(50);
		}
		if (ret)
			return ret;
	}
	for (i = 0; i < 4; i++)
		if (as1630_reg_read(a, 0x60 + i, &b[i]))
			return -EIO;
	as1630_reg_write(a, 0x50, 0x90);
	return 0;
}

static int as1630_wait_3c(struct as1630 *a)
{
	int i;
	u8 v = 0;

	for (i = 0; i < 200; i++) {
		if (as1630_reg_read(a, 0x3c, &v))
			return -EIO;
		if (v == 0xff)
			return 0;
		udelay(50);
	}
	return -ETIMEDOUT;
}

static int as1630_setpara(struct as1630 *a, u8 id, u32 val)
{
	int i, ret;

	ret = as1630_wait_3c(a);
	if (ret)
		return ret;
	for (i = 0; i < 4; i++)
		if (as1630_reg_write(a, 0x7c + i, (val >> (24 - 8 * i)) & 0xff))
			return -EIO;
	return as1630_reg_write(a, 0x3c, id);
}

static int as1630_getpara(struct as1630 *a, u8 id, u32 *out)
{
	u8 b[4];
	int i, ret;

	ret = as1630_wait_3c(a);
	if (ret)
		return ret;
	if (as1630_reg_write(a, 0x3c, id | 0x80))
		return -EIO;
	ret = as1630_wait_3c(a);
	if (ret)
		return ret;
	for (i = 0; i < 4; i++)
		if (as1630_reg_read(a, 0x7c + i, &b[i]))
			return -EIO;
	*out = ((u32)b[0] << 24) | ((u32)b[1] << 16) | ((u32)b[2] << 8) | b[3];
	return 0;
}

static int as1630_pll2(struct as1630 *a, int sel)
{
	int ret;

	ret = as1630_reg_write(a, 0x5d, as1630_default_table[sel * 4 + 0]);
	if (!ret)
		ret = as1630_reg_write(a, 0x2f, as1630_default_table[sel * 4 + 1]);
	if (!ret)
		ret = as1630_reg_write(a, 0x0e, as1630_default_table[sel * 4 + 3]);
	return ret;
}

static int as1630_loadfw(struct as1630 *a, int *bad_out)
{
	int i, bad = 0, ret;

	as1630_reg_write(a, 0x54, 0);
	as1630_reg_write(a, 0x01, 2);
	for (i = 0; i < 2399; i++) {
		ret = as1630_ram_write(a, kylin630_fw_addr[i], kylin630_fw_data[i]);
		if (ret) {
			as1630_emit(a, "loadfw: ram_write fail at %d (addr %08x) ret %d\n",
				    i, kylin630_fw_addr[i], ret);
			break;
		}
	}
	as1630_reg_write(a, 0x05, 1);
	for (i = 0; i < 2399; i++) {
		u32 v = 0;
		ret = as1630_ram_read(a, kylin630_fw_addr[i], &v);
		if (ret || v != kylin630_fw_data[i])
			bad++;
	}
	if (bad)
		as1630_reg_write(a, 0x05, 2);
	*bad_out = bad;
	return 0;
}

static int as1630_init(struct as1630 *a, int sel)
{
	int bad = 0, ret;

	ret = as1630_pll2(a, sel);
	as1630_emit(a, "init sel=%d pll2: %d\n", sel, ret);
	as1630_loadfw(a, &bad);
	as1630_emit(a, "init loadfw: %d bad of 2399\n", bad);
	ret = as1630_reg_write(a, 0x0b, as1630_default_table[sel * 4 + 2]);
	ret |= as1630_reg_write(a, 0x54, 1);
	as1630_emit(a, "init defaults: %d\n", ret);
	ret = as1630_setpara(a, 0x21, 0);
	as1630_emit(a, "init iir(0x21)=0: %d\n", ret);
	ret = as1630_setpara(a, 0x22, 5);	/* ToneAmp(0x10) = 5 */
	as1630_emit(a, "init toneamp(0x22)=5: %d\n", ret);
	return 0;
}

static int as1630_do_reset(struct as1630 *a)
{
	if (!a->reset)
		return -ENODEV;
	gpiod_set_value_cansleep(a->reset, 0);
	msleep(5);
	gpiod_set_value_cansleep(a->reset, 1);
	msleep(5);
	return 0;
}

static int as1630_parse_and_run(struct as1630 *a, char *input)
{
	char *argv[4];
	char *p = input;
	int argc = 0, ret;
	unsigned int reg, val, addr;

	while (argc < 4 && (argv[argc] = strsep(&p, " \t\n\r")))
		if (*argv[argc])
			argc++;

	if (argc == 0)
		return -EINVAL;
	if (!strcmp(argv[0], "clear")) {
		a->out_len = 0;
		return 0;
	}
	if (!strcmp(argv[0], "reset")) {
		ret = as1630_do_reset(a);
		as1630_emit(a, "reset: %d\n", ret);
		return 0;
	}
	if (!strcmp(argv[0], "init")) {
		val = 1;
		if (argc >= 2)
			kstrtouint(argv[1], 0, &val);
		if (val > 2)
			val = 1;
		as1630_init(a, (int)val);
		return 0;
	}
	if (!strcmp(argv[0], "setpara") && argc >= 3) {
		kstrtouint(argv[1], 0, &reg);
		kstrtouint(argv[2], 0, &val);
		ret = as1630_setpara(a, reg, val);
		as1630_emit(a, "setpara %02x <- %08x (ret %d)\n", reg, val, ret);
		return 0;
	}
	if (!strcmp(argv[0], "getpara") && argc >= 2) {
		u32 v = 0;
		kstrtouint(argv[1], 0, &reg);
		ret = as1630_getpara(a, reg, &v);
		as1630_emit(a, "getpara %02x = %08x (ret %d)\n", reg, v, ret);
		return 0;
	}
	if (!strcmp(argv[0], "api")) {
		u8 v = 0;
		ret = as1630_reg_read(a, 0x68, &v);
		as1630_emit(a, "api(0x68) = %02x (ret %d)\n", v, ret);
		return 0;
	}
	if (!strcmp(argv[0], "dump")) {
		unsigned int r;
		u8 v;

		for (r = 0; r < 256; r++) {
			ret = as1630_reg_read(a, (u8)r, &v);
			if (r % 16 == 0)
				as1630_emit(a, "\n%02x: ", r);
			as1630_emit(a, ret ? "-- " : "%02x ", v);
		}
		as1630_emit(a, "\n");
		return 0;
	}
	if (!strcmp(argv[0], "rd") && argc >= 2) {
		u8 v = 0;
		kstrtouint(argv[1], 0, &reg);
		ret = as1630_reg_read(a, reg, &v);
		as1630_emit(a, "rd %02x = %02x (ret %d)\n", reg, v, ret);
		return 0;
	}
	if (!strcmp(argv[0], "wr") && argc >= 3) {
		kstrtouint(argv[1], 0, &reg);
		kstrtouint(argv[2], 0, &val);
		ret = as1630_reg_write(a, reg, val);
		as1630_emit(a, "wr %02x <- %02x (ret %d)\n", reg, val, ret);
		return 0;
	}
	if (!strcmp(argv[0], "rr") && argc >= 2) {
		u32 v = 0;
		kstrtouint(argv[1], 0, &addr);
		ret = as1630_ram_read(a, addr, &v);
		as1630_emit(a, "rr %08x = %08x (ret %d)\n", addr, v, ret);
		return 0;
	}
	if (!strcmp(argv[0], "rw") && argc >= 3) {
		kstrtouint(argv[1], 0, &addr);
		kstrtouint(argv[2], 0, &val);
		ret = as1630_ram_write(a, addr, val);
		as1630_emit(a, "rw %08x <- %08x (ret %d)\n", addr, val, ret);
		return 0;
	}
	as1630_emit(a, "usage: rd <reg> | wr <reg> <val> | rr <addr> | rw <addr> <val> | init [0-2] | setpara <id> <val> | getpara <id> | api | reset | clear\n");
	return 0;
}

static ssize_t as1630_proc_read(struct file *f, char __user *buf, size_t len, loff_t *ppos)
{
	struct as1630 *a = pde_data(file_inode(f));
	size_t n;

	mutex_lock(&a->lock);
	if (*ppos >= a->out_len) {
		mutex_unlock(&a->lock);
		return 0;
	}
	n = min(len, a->out_len - *ppos);
	if (copy_to_user(buf, a->out + *ppos, n)) {
		mutex_unlock(&a->lock);
		return -EFAULT;
	}
	*ppos += n;
	mutex_unlock(&a->lock);
	return n;
}

static ssize_t as1630_proc_write(struct file *f, const char __user *buf, size_t len, loff_t *ppos)
{
	struct as1630 *a = pde_data(file_inode(f));
	char *tmp;
	int ret;

	if (len > 200)
		len = 200;
	tmp = memdup_user_nul(buf, len);
	if (IS_ERR(tmp))
		return PTR_ERR(tmp);
	mutex_lock(&a->lock);
	ret = as1630_parse_and_run(a, tmp);
	mutex_unlock(&a->lock);
	kfree(tmp);
	return ret ? ret : len;
}

static const struct proc_ops as1630_proc_ops = {
	.proc_read = as1630_proc_read,
	.proc_write = as1630_proc_write,
};

static int as1630_probe(struct spi_device *spi)
{
	struct as1630 *a;
	struct proc_dir_entry *de;

	a = devm_kzalloc(&spi->dev, sizeof(*a), GFP_KERNEL);
	if (!a)
		return -ENOMEM;
	a->spi = spi;
	mutex_init(&a->lock);
	a->reset = devm_gpiod_get_optional(&spi->dev, "reset", GPIOD_OUT_HIGH);
	if (IS_ERR(a->reset))
		a->reset = NULL;

	spi->mode = SPI_MODE_0;
	spi->bits_per_word = 8;

	de = proc_create_data("as1630", 0666, NULL, &as1630_proc_ops, a);
	if (!de)
		return -ENOMEM;
	as1630_emit(a, "as1630 probe: spi=%s mode=%d speed=%d reset=%s\n",
		    dev_name(&spi->dev), spi->mode, spi->max_speed_hz,
		    a->reset ? "yes" : "no");
	{
		u8 v = 0;
		int rret = as1630_reg_read(a, 0x68, &v);
		u8 w = 0;

		dev_info(&spi->dev, "as1630 probe ok (%s), rd 0x68 = %02x ret %d, rd 0x65 = %02x ret %d\n",
			 dev_name(&spi->dev), v, rret, w, as1630_reg_read(a, 0x65, &w));
	}
	dev_info(&spi->dev, "as1630 probe ok (%s)\n", dev_name(&spi->dev));
	return 0;
}

static void as1630_remove(struct spi_device *spi)
{
	remove_proc_entry("as1630", NULL);
}

static const struct of_device_id as1630_of_match[] = {
	{ .compatible = "saisi,as1630" },
	{ }
};
MODULE_DEVICE_TABLE(of, as1630_of_match);

static struct spi_driver as1630_driver = {
	.driver = {
		.name = "as1630",
		.of_match_table = as1630_of_match,
	},
	.probe = as1630_probe,
	.remove = as1630_remove,
};
module_spi_driver(as1630_driver);

MODULE_DESCRIPTION("AS1630 SLIC SPI probe/init (debug)");
MODULE_LICENSE("GPL");
