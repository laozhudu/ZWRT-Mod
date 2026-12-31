// SPDX-License-Identifier: GPL-2.0-only
/*
 * slicprobe: debug register/gpio poker for the G7615AV5 POTS bring-up.
 * /proc/slicprobe commands:
 *   prd <off>                    read 32-bit pinctrl register at 0x10e20000+off
 *   pwr <off> <val>              write 32-bit pinctrl register
 *   gset <chip> <line>           drive gpio high via SET register
 *   gclr <chip> <line>           drive gpio low via CLEAR register
 *   gget <chip> <line>           read gpio DATA bit
 *   gdir <chip> <line> <0|1>     direction 0=input 1=output
 *   msleep <ms>                  sleep
 */
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/proc_fs.h>
#include <linux/mutex.h>
#include <linux/uaccess.h>
#include <linux/io.h>
#include <linux/delay.h>
#include <linux/string.h>

#define ZX_PINCTRL_BASE 0x10e20000UL
#define ZX_GPIO_BASE    0x10d10000UL
#define ZX_GPIO_STRIDE  0x40UL

static DEFINE_MUTEX(sp_lock);
static char sp_out[4096];
static size_t sp_len;

static void sp_emit(const char *fmt, ...)
{
	va_list ap;
	int n;

	if (sp_len >= sizeof(sp_out) - 1)
		return;
	va_start(ap, fmt);
	n = vscnprintf(sp_out + sp_len, sizeof(sp_out) - sp_len, fmt, ap);
	va_end(ap);
	if (n > 0)
		sp_len += n;
}

static int sp_run(char *s)
{
	char *argv[6];
	char *p = s;
	int argc = 0;

	while (argc < 6 && (argv[argc] = strsep(&p, " \t\n\r")))
		if (*argv[argc])
			argc++;
	if (!argc)
		return -EINVAL;

	if (!strcmp(argv[0], "prd") && argc >= 2) {
		unsigned long off;
		void __iomem *b;
		u32 v;

		if (kstrtoul(argv[1], 0, &off) || off > 0xf0)
			return -EINVAL;
		b = ioremap(ZX_PINCTRL_BASE, 0x100);
		v = readl(b + off);
		iounmap(b);
		sp_emit("prd %03lx = %08x\n", off, v);
		return 0;
	}
	if (!strcmp(argv[0], "pwr") && argc >= 3) {
		unsigned long off, val;
		void __iomem *b;

		if (kstrtoul(argv[1], 0, &off) || off > 0xf0)
			return -EINVAL;
		if (kstrtoul(argv[2], 0, &val))
			return -EINVAL;
		b = ioremap(ZX_PINCTRL_BASE, 0x100);
		writel((u32)val, b + off);
		iounmap(b);
		sp_emit("pwr %03lx <- %08lx\n", off, val);
		return 0;
	}
	if (argc >= 3 && (!strcmp(argv[0], "gset") || !strcmp(argv[0], "gclr") ||
			  !strcmp(argv[0], "gget"))) {
		unsigned long chip, line;
		void __iomem *b;
		u32 v;

		if (kstrtoul(argv[1], 0, &chip) || chip > 5)
			return -EINVAL;
		if (kstrtoul(argv[2], 0, &line) || line > 15)
			return -EINVAL;
		b = ioremap(ZX_GPIO_BASE + chip * ZX_GPIO_STRIDE, ZX_GPIO_STRIDE);
		if (!strcmp(argv[0], "gset")) {
			writew(BIT(line), b + 0x18);
			v = 1;
		} else if (!strcmp(argv[0], "gclr")) {
			writew(BIT(line), b + 0x1c);
			v = 0;
		} else {
			v = !!(readw(b + 0x14) & BIT(line));
		}
		iounmap(b);
		sp_emit("%s chip%lu line%lu = %u\n", argv[0], chip, line, v);
		return 0;
	}
	if (!strcmp(argv[0], "gdir") && argc >= 4) {
		unsigned long chip, line, dir;
		void __iomem *b;
		u16 v;

		if (kstrtoul(argv[1], 0, &chip) || chip > 5)
			return -EINVAL;
		if (kstrtoul(argv[2], 0, &line) || line > 15)
			return -EINVAL;
		if (kstrtoul(argv[3], 0, &dir))
			return -EINVAL;
		b = ioremap(ZX_GPIO_BASE + chip * ZX_GPIO_STRIDE, ZX_GPIO_STRIDE);
		v = readw(b);
		if (dir)
			v |= BIT(line);
		else
			v &= ~BIT(line);
		writew(v, b);
		iounmap(b);
		sp_emit("gdir chip%lu line%lu <- %lu\n", chip, line, dir);
		return 0;
	}
	if (!strcmp(argv[0], "msleep") && argc >= 2) {
		unsigned long ms;

		if (kstrtoul(argv[1], 0, &ms))
			return -EINVAL;
		msleep(ms);
		return 0;
	}
	sp_emit("usage: prd <off> | pwr <off> <val> | gset/gclr/gget <chip> <line> | gdir <chip> <line> <0|1> | msleep <ms>\n");
	return 0;
}

static ssize_t slicprobe_read(struct file *f, char __user *buf, size_t len, loff_t *ppos)
{
	size_t n;

	mutex_lock(&sp_lock);
	if (*ppos >= sp_len) {
		mutex_unlock(&sp_lock);
		return 0;
	}
	n = min(len, sp_len - (size_t)*ppos);
	if (copy_to_user(buf, sp_out + *ppos, n)) {
		mutex_unlock(&sp_lock);
		return -EFAULT;
	}
	*ppos += n;
	mutex_unlock(&sp_lock);
	return n;
}

static ssize_t slicprobe_write(struct file *f, const char __user *buf, size_t len, loff_t *ppos)
{
	char *tmp;
	int ret;

	if (len > 200)
		len = 200;
	tmp = memdup_user_nul(buf, len);
	if (IS_ERR(tmp))
		return PTR_ERR(tmp);
	mutex_lock(&sp_lock);
	sp_len = 0;
	ret = sp_run(tmp);
	mutex_unlock(&sp_lock);
	kfree(tmp);
	return ret ? ret : len;
}

static const struct proc_ops slicprobe_pops = {
	.proc_read = slicprobe_read,
	.proc_write = slicprobe_write,
};

static struct proc_dir_entry *sp_de;

static int __init slicprobe_init(void)
{
	sp_de = proc_create("slicprobe", 0666, NULL, &slicprobe_pops);
	if (!sp_de)
		return -ENOMEM;
	pr_info("slicprobe: loaded\n");
	return 0;
}

static void __exit slicprobe_exit(void)
{
	remove_proc_entry("slicprobe", NULL);
}

module_init(slicprobe_init);
module_exit(slicprobe_exit);
MODULE_DESCRIPTION("G7615AV5 SLIC probe register/gpio poker");
MODULE_LICENSE("GPL");
