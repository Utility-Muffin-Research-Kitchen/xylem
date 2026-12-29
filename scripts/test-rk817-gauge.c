// SPDX-License-Identifier: GPL-2.0-only
/*
 * The RK817 battery gauge against a stand-in for the PMIC's registers:
 * scripts/test-rk817-gauge.sh compiles it with the kernel's driver (DRIVER)
 * and one board's battery (board.h). The first half is what the driver needs
 * of the kernel; the tests only use what the kernel would: probe, the plug
 * interrupts, the monitor's work, suspend, resume and the properties.
 */
#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "board.h"

/* ── The kernel ─────────────────────────────────────────────────────── */

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef unsigned int gfp_t;

#define __maybe_unused __attribute__((unused))
#define BIT(n) (1UL << (n))
#define GENMASK(h, l) (((~0UL) << (l)) & (~0UL >> (63 - (h))))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define container_of(p, t, m) ((t *)((char *)(p) - __builtin_offsetof(t, m)))
#define max(a, b) ((a) > (b) ? (a) : (b))
#define min(a, b) ((a) < (b) ? (a) : (b))
#define clamp(v, l, h) min(max(v, l), h)
#define swap(a, b) do { __typeof__(a) t_ = (a); (a) = (b); (b) = t_; } while (0)
#define GFP_KERNEL 0
#define IS_ERR(p) ((unsigned long)(p) > -4096UL)
#define module_platform_driver(d) static struct platform_driver *the_driver = &d
#define MODULE_DESCRIPTION(s)
#define MODULE_AUTHOR(s)
#define MODULE_LICENSE(s)
#define MODULE_ALIAS(s)
#define EXPORT_SYMBOL_GPL(s)

static int verbose;
static void say(const char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	if (verbose)
		vprintf(fmt, ap);
	va_end(ap);
}
#define dev_dbg(d, ...) say("    " __VA_ARGS__)
#define dev_info(d, ...) say("    " __VA_ARGS__)
#define dev_warn(d, ...) say("    " __VA_ARGS__)
#define dev_emerg(d, ...) say("    " __VA_ARGS__)
#define dev_err_probe(d, err, ...) (say("    " __VA_ARGS__), (err))

static u32 get_unaligned_be16(const void *p) { const u8 *b = p; return b[0] << 8 | b[1]; }
static u32 get_unaligned_be32(const void *p) { const u8 *b = p; return (u32)b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]; }
static u32 get_unaligned_le24(const void *p) { const u8 *b = p; return b[2] << 16 | b[1] << 8 | b[0]; }
static void put_unaligned_be16(u32 v, void *p) { u8 *b = p; b[0] = v >> 8; b[1] = v; }
static void put_unaligned_be32(u32 v, void *p) { u8 *b = p; b[0] = v >> 24; b[1] = v >> 16; b[2] = v >> 8; b[3] = v; }
static void put_unaligned_le24(u32 v, void *p) { u8 *b = p; b[2] = v >> 16; b[1] = v >> 8; b[0] = v; }

struct device_node { int unused; };
struct fwnode_handle { int unused; };
struct dev_pm_ops;
struct device { struct device *parent; struct device_node *of_node; void *drvdata; };
struct device_node_fw { struct fwnode_handle fwnode; };
struct platform_device { struct device dev; };
struct device_driver { const char *name; const struct dev_pm_ops *pm; };
struct platform_driver { int (*probe)(struct platform_device *); struct device_driver driver; };
struct dev_pm_ops { int (*suspend)(struct device *); int (*resume)(struct device *); };
#define SIMPLE_DEV_PM_OPS(n, s, r) const struct dev_pm_ops n = { s, r }

static void *dev_get_drvdata(struct device *d) { return d->drvdata; }
static void platform_set_drvdata(struct platform_device *p, void *d) { p->dev.drvdata = d; }
static int platform_get_irq(struct platform_device *p, int n) { return n + 1; }
static void *devm_kzalloc(struct device *d, size_t n, gfp_t f) { return calloc(1, n); }
static int devm_add_action_or_reset(struct device *d, void (*f)(void *), void *p) { return 0; }

/* Interrupts and the monitor's work: kept, for the tests to run */
typedef int irqreturn_t;
typedef irqreturn_t (*irq_handler_t)(int, void *);
#define IRQ_HANDLED 1
#define IRQF_TRIGGER_RISING 1
#define IRQF_ONESHOT 2
static irq_handler_t plug_isr[3];
static void *isr_data;
static int devm_request_threaded_irq(struct device *d, int irq, irq_handler_t h, irq_handler_t t,
				     unsigned long f, const char *n, void *data)
{
	plug_isr[irq] = t;
	isr_data = data;
	return 0;
}

struct work_struct { int unused; };
struct delayed_work { struct work_struct work; };
static void (*monitor)(struct work_struct *);
static struct delayed_work *monitor_work;
static bool monitor_queued;
static int system_percpu_wq;
static int __maybe_unused system_freezable_power_efficient_wq;
#define HZ 1000
#define msecs_to_jiffies(ms) (ms)
static int devm_delayed_work_autocancel(struct device *d, struct delayed_work *w, void (*f)(struct work_struct *))
{
	monitor = f;
	monitor_work = w;
	return 0;
}
#define mod_delayed_work(q, w, ms) ((void)(q), (void)(ms), (void)(w), monitor_queued = true)
#define queue_delayed_work(q, w, ms) mod_delayed_work(q, w, ms)
static void cancel_delayed_work_sync(struct delayed_work *w) { monitor_queued = false; }

/* For patch 0070's look for a cable, which only has to compile: time stands still */
typedef int64_t ktime_t;
static unsigned long __maybe_unused jiffies;
#define time_before(a, b) ((long)((a) - (b)) < 0)
static ktime_t ktime_get(void) { return 0; }
static long long ktime_ms_delta(ktime_t later, ktime_t earlier) { return (later - earlier) / 1000000; }
static void msleep(unsigned int ms) { }
#define regmap_read_poll_timeout(m, reg, v, cond, sleep_us, timeout_us) \
	({ regmap_read(m, reg, &(v)); (cond) ? 0 : -ETIMEDOUT; })

/* The PMIC: its registers, and that a count written to Q_INIT is taken up */
struct regmap { u8 r[256]; int transfers; };
static struct regmap pmic;
static int regmap_bulk_read(struct regmap *m, unsigned int reg, void *v, size_t n)
{
	m->transfers++;
	memcpy(v, &m->r[reg], n);
	return 0;
}
static int regmap_bulk_write(struct regmap *m, unsigned int reg, const void *v, size_t n)
{
	m->transfers++;
	memcpy(&m->r[reg], v, n);
	if (reg == 0x70)
		memcpy(&m->r[0x74], v, n);
	return 0;
}
/* The driver passes both int and unsigned int */
#define regmap_read(m, reg, v) ({ (m)->transfers++; *(v) = (m)->r[reg]; 0; })
static int regmap_write(struct regmap *m, unsigned int reg, unsigned int v)
{
	u8 b = v;

	return regmap_bulk_write(m, reg, &b, 1);
}
static int regmap_write_bits(struct regmap *m, unsigned int reg, unsigned int mask, unsigned int v)
{
	m->transfers++;
	return regmap_write(m, reg, (m->r[reg] & ~mask) | (v & mask));
}
static int __maybe_unused regmap_clear_bits(struct regmap *m, unsigned int reg, unsigned int mask)
{
	return regmap_write_bits(m, reg, mask, 0);
}

enum power_supply_property {
	POWER_SUPPLY_PROP_PRESENT, POWER_SUPPLY_PROP_STATUS, POWER_SUPPLY_PROP_CHARGE_TYPE,
	POWER_SUPPLY_PROP_CHARGE_FULL, POWER_SUPPLY_PROP_CHARGE_FULL_DESIGN, POWER_SUPPLY_PROP_CHARGE_EMPTY_DESIGN,
	POWER_SUPPLY_PROP_CHARGE_NOW, POWER_SUPPLY_PROP_CONSTANT_CHARGE_VOLTAGE_MAX, POWER_SUPPLY_PROP_VOLTAGE_AVG,
	POWER_SUPPLY_PROP_VOLTAGE_BOOT, POWER_SUPPLY_PROP_VOLTAGE_OCV, POWER_SUPPLY_PROP_CONSTANT_CHARGE_CURRENT_MAX,
	POWER_SUPPLY_PROP_CURRENT_AVG, POWER_SUPPLY_PROP_VOLTAGE_MIN_DESIGN, POWER_SUPPLY_PROP_CAPACITY,
	POWER_SUPPLY_PROP_VOLTAGE_MAX_DESIGN, POWER_SUPPLY_PROP_ONLINE, POWER_SUPPLY_PROP_USB_TYPE,
};
enum { POWER_SUPPLY_STATUS_UNKNOWN, POWER_SUPPLY_STATUS_CHARGING, POWER_SUPPLY_STATUS_DISCHARGING,
	POWER_SUPPLY_STATUS_NOT_CHARGING, POWER_SUPPLY_STATUS_FULL };
enum { POWER_SUPPLY_CHARGE_TYPE_UNKNOWN, POWER_SUPPLY_CHARGE_TYPE_NONE, POWER_SUPPLY_CHARGE_TYPE_TRICKLE,
	POWER_SUPPLY_CHARGE_TYPE_FAST, POWER_SUPPLY_CHARGE_TYPE_STANDARD };
enum { POWER_SUPPLY_USB_TYPE_UNKNOWN, POWER_SUPPLY_USB_TYPE_SDP, POWER_SUPPLY_USB_TYPE_DCP };
enum { POWER_SUPPLY_TYPE_BATTERY, POWER_SUPPLY_TYPE_USB };
union power_supply_propval { int intval; const char *strval; };
struct power_supply;
struct power_supply_desc {
	const char *name;
	int type;
	unsigned long usb_types;
	const enum power_supply_property *properties;
	size_t num_properties;
	int (*get_property)(struct power_supply *, enum power_supply_property, union power_supply_propval *);
	int (*set_property)(struct power_supply *, enum power_supply_property, const union power_supply_propval *);
	int (*property_is_writeable)(struct power_supply *, enum power_supply_property);
};
struct power_supply_config { void *drv_data; void *fwnode; };
struct power_supply { const struct power_supply_desc *desc; void *drv_data; };
struct power_supply_battery_ocv_table { int ocv; int capacity; };
#define POWER_SUPPLY_OCV_TEMP_MAX 20
struct power_supply_battery_info {
	int charge_full_design_uah, voltage_min_design_uv, voltage_max_design_uv;
	int constant_charge_voltage_max_uv, constant_charge_current_max_ua, charge_term_current_ua;
	int ocv_temp[POWER_SUPPLY_OCV_TEMP_MAX];
	const struct power_supply_battery_ocv_table *ocv_table[POWER_SUPPLY_OCV_TEMP_MAX];
	int ocv_table_size[POWER_SUPPLY_OCV_TEMP_MAX];
};

static const struct power_supply_battery_ocv_table table[] = { OCV_TABLE };
static struct power_supply_battery_info battery = {
	.charge_full_design_uah = FULL_DESIGN_UAH, .voltage_min_design_uv = MIN_UV, .voltage_max_design_uv = MAX_UV,
	.constant_charge_voltage_max_uv = CHARGE_UV, .constant_charge_current_max_ua = CHARGE_UA,
	.charge_term_current_ua = TERM_UA,
	.ocv_temp = { 20 }, .ocv_table = { table }, .ocv_table_size = { ARRAY_SIZE(table) },
};
static struct power_supply supply[2]; /* the battery, the charger */
static struct power_supply *devm_power_supply_register(struct device *d, const struct power_supply_desc *desc,
						       const struct power_supply_config *cfg)
{
	struct power_supply *ps = &supply[desc->type];

	ps->desc = desc;
	ps->drv_data = cfg->drv_data;
	return ps;
}
static void *power_supply_get_drvdata(struct power_supply *ps) { return ps->drv_data; }
static void power_supply_changed(struct power_supply *ps) { }
static int power_supply_get_battery_info(struct power_supply *ps, struct power_supply_battery_info **i) { *i = &battery; return 0; }
static void __maybe_unused power_supply_put_battery_info(struct power_supply *ps, struct power_supply_battery_info *i) { }

struct of_node_stub { struct fwnode_handle fwnode; };
#define device_node of_node_stub
static struct of_node_stub charger_node;
static struct of_node_stub *of_get_child_by_name(void *n, const char *name) { return &charger_node; }
static void of_node_put(struct of_node_stub *n) { }
/* The driver passes both int and u32 */
static int of_property_read_u32(struct of_node_stub *n, const char *name, void *v)
{
	/* Left out: without it the driver doesn't start patch 0070's look for a cable */
	if (!strcmp(name, "xylem,otg-cable-microvolt"))
		return -EINVAL;
	*(int *)v = strstr(name, "resistor") ? 10000 : strstr(name, "enter") ? 150000 : 100000;
	return 0;
}

#include "ocv2cap.h"
#include DRIVER

/* ── The battery and the unit ───────────────────────────────────────── */

/*
 * Gray's (an MLP1's) calibration, as its PMIC has it: 70 uV a count, 12 mV.
 * With low_calibration, one whose span is 1% smaller: 71 uV and -28 mV, so a
 * register near 0 is a voltage below zero.
 */
#define VCALIB0 0x804a
static int vcalib1 = 0xdff2;
static void low_calibration(bool on) { vcalib1 = on ? 0xdf00 : 0xdff2; }
static int raw_of(int uv)
{
	int k = (4025 - 2300) * 1000 / (vcalib1 - VCALIB0);

	return (uv - (4025 - k * vcalib1 / 1000) * 1000) / k;
}
static void set16(int reg, int v) { pmic.r[reg] = v >> 8; pmic.r[reg + 1] = v; }

/* The open circuit voltage at a percentage, from the board's own table */
static int ocv_at(double pct)
{
	int i;

	for (i = 1; i < (int)ARRAY_SIZE(table); i++)
		if (pct >= table[i].capacity)
			return table[i].ocv + (pct - table[i].capacity) * (table[i - 1].ocv - table[i].ocv) /
						      (table[i - 1].capacity - table[i].capacity);
	return table[ARRAY_SIZE(table) - 1].ocv;
}

/* and what the driver's table lookup makes of a voltage */
static int table_at(int uv) { return power_supply_batinfo_ocv2cap(&battery, uv, 20); }

#define FCC (FULL_DESIGN_UAH / 1000)
#define SAGS 60000 /* under a load of about 0.6 A */

static void counter(double pct)
{
	put_unaligned_be32((int)(FCC * pct / 100) * 3600 / 172 * 1000, &pmic.r[0x74]);
}
static double counter_now(void)
{
	return (int)get_unaligned_be32(&pmic.r[0x74]) / 3600.0 * 172 / 1000 / FCC * 100;
}
static void saved(int soc) { put_unaligned_le24(soc, &pmic.r[0x9a]); }
static int saved_now(void) { return get_unaligned_le24(&pmic.r[0x9a]); }
static void voltage(int uv) { set16(0x78, raw_of(uv)); }
static void current_ma(int ma) { set16(0x7a, ma * 1000 / 172); }
static void rested(int uv, bool live)
{
	set16(0x5a, raw_of(uv));
	set16(0x5c, raw_of(uv));
	pmic.r[0x57] = (pmic.r[0x57] & ~2) | 0xc | (live ? 2 : 0);
}
/* The charger: in or not, and what it says it does (0 off, 2 charging, 4 full) */
static void charger(bool in, int status)
{
	pmic.r[0xf0] = in ? 0x40 : 0;
	pmic.r[0xeb] = 0x80 | status << 4;
	current_ma(in ? (status == 2 ? 1000 : 0) : -600);
}

static struct platform_device pdev;
static struct device parent;
static struct rk808 rk808;

static int prop(enum power_supply_property p)
{
	union power_supply_propval v = { .intval = -1 };

	supply[0].desc->get_property(&supply[0], p, &v);
	return v.intval;
}
static int percent(void) { return prop(POWER_SUPPLY_PROP_CAPACITY); }
static int look(void) /* the monitor, as queued */
{
	if (monitor_queued) {
		monitor_queued = false;
		monitor(&monitor_work->work);
	}
	return percent();
}
/* A PMIC that has been set up before, off the charger, all agreeing on pct */
static void pack(double pct)
{
	memset(&pmic, 0, sizeof(pmic));
	set16(0x93, VCALIB0);
	set16(0x95, vcalib1);
	put_unaligned_le24(FCC, &pmic.r[0xa0]);
	pmic.r[0x6f] = 0x7a; /* OFF_CNT, as all three units read */
	pmic.r[0xe6] = 0xc2;
	set16(0x6b, raw_of(ocv_at(pct)));
	counter(pct);
	saved(pct * 1000);
	charger(false, 0);
	voltage(ocv_at(pct) - SAGS);
}
static int boot(void)
{
	monitor_queued = false;
	rk808.regmap = &pmic;
	parent.drvdata = &rk808;
	memset(&pdev, 0, sizeof(pdev));
	pdev.dev.parent = &parent;
	if (the_driver->probe(&pdev))
		return -1;
	return look();
}
static void suspend(void) { the_driver->driver.pm->suspend(&pdev.dev); }
static void resume(void) { the_driver->driver.pm->resume(&pdev.dev); }
static void plug(bool in, int status)
{
	charger(in, status);
	plug_isr[in ? 1 : 2](0, isr_data);
}

/* ── The tests ──────────────────────────────────────────────────────── */

static int passed, failed;
static void result(bool ok, const char *fmt, ...)
{
	va_list ap;

	ok ? passed++ : failed++;
	printf("%s ", ok ? "ok  " : "FAIL");
	va_start(ap, fmt);
	vprintf(fmt, ap);
	va_end(ap);
	printf("\n");
}
static bool near(double a, double b, double by) { return a - b <= by && b - a <= by; }

/* Every percentage through a boot: the worst answer */
static void sweep(const char *what, bool in, int offset_uv)
{
	int pct, got, worst = 0, at = 0, said = 0;

	for (pct = 0; pct <= 100; pct++) {
		pack(pct);
		charger(in, in ? 2 : 0);
		voltage(ocv_at(pct) + offset_uv);
		got = boot();
		if (abs(got - pct) > abs(worst))
			worst = got - pct, at = pct, said = got;
	}
	result(abs(worst) <= 1, "%s: 0 to 100%% kept within a point (worst: %d%% read %d%%)", what, at, said);
}

/* A power-on: what the counter says, whatever BAT_VOL reads that early */
static void power_on(const char *what, double soc, double count, int pwron_uv, bool in)
{
	int raw, got, worst = count;

	for (raw = 0; raw < raw_of(pwron_uv); raw += 214) { /* 15 mV */
		pack(count);
		saved(soc * 1000);
		charger(in, in ? 2 : 0);
		set16(0x6b, raw_of(pwron_uv));
		pmic.r[0x6f] = 0;
		set16(0x78, raw);
		got = boot();
		if (!near(got, count, near(worst, count, 0.01) ? 0 : abs(worst - (int)count)))
			worst = got;
	}
	result(near(worst, count, 1), "%s: reads %d%% at worst", what, worst);
}

int main(void)
{
	int i, got, was;

	verbose = getenv("VERBOSE") != NULL;
	setvbuf(stdout, NULL, _IOLBF, 0);
	printf("%s: %d mAh, table %d to %d uV\n", BOARD, FCC, table[ARRAY_SIZE(table) - 1].ocv, table[0].ocv);

	/* Boots */
	pack(100);
	got = boot();
	result(got == 100 && saved_now() >= 99900, "reboot at 100%%: reads %d%%, saves %d", got, saved_now());
	sweep("reboot off the charger", false, -SAGS);
	sweep("reboot on the charger", true, 80000);
	pack(63);
	for (i = 0; i < 20; i++)
		got = boot();
	result(near(got, 63, 1), "20 reboots in a row at 63%%: reads %d%%", got);

	/* PWRON_VOL is the voltage of the last power-on, not of a reboot */
	pack(40);
	set16(0x6b, raw_of(ocv_at(95)));
	got = boot();
	result(near(got, 40, 1), "powered on at 95%%, rebooted at 40%%: reads %d%%", got);

	pack(100);
	counter(-1);
	voltage(ocv_at(98) - SAGS);
	got = boot();
	result(got == 100, "saved 100%% (100000), counter below zero: reads %d%%", got);
	pack(40);
	counter(-3);
	got = boot();
	result(near(got, 40, 1), "saved 40%%, counter below zero: reads %d%%, not 0%%", got);
	pack(80);
	saved(0xffffff);
	got = boot();
	was = table_at(ocv_at(80) - SAGS);
	result(got >= was && got <= 81, "saved value out of range, counter 80%%, voltage %d%%: reads %d%%", was, got);
	pack(70);
	counter(20);
	got = boot();
	result(got >= 60 && got <= 71, "counter 20%%, saved 70%%, voltage of 70%%: reads %d%%", got);
	pack(90);
	counter(25);
	saved(25000);
	got = boot();
	was = table_at(ocv_at(90) - SAGS);
	result(near(got, was, 1), "charged while off, counter and saved 25%%, voltage %d%%: reads %d%%", was, got);
	pack(90);
	counter(-3);
	saved(0);
	got = boot();
	result(near(got, was, 1), "charged while off, counter below zero, saved 0%%, voltage %d%%: reads %d%%", was, got);
	/*
	 * A power-on. BAT_VOL is an average that starts from 0 there, so it can
	 * be anything up to the battery's voltage: the worst of all of them.
	 */
	power_on("power-on after hours off, saved and counter 60%", 60, 60, ocv_at(60), false);
	power_on("charged while off, saved 20%, counter 90%", 20, 90, ocv_at(90), false);
	power_on("the same, on the charger still", 20, 90, ocv_at(90) + 80000, true);
	power_on("charged while off, saved 20%, counter 40%, on the charger still", 20, 40, ocv_at(40) + 130000, true);
	power_on("a short charge while off, saved 63%, counter 71%", 63, 71, ocv_at(71) + 20000, false);
	power_on("charged while off, saved 63%, counter 76%, just unplugged", 63, 76, ocv_at(76) + 60000, false);
	power_on("drained while off, saved 60%, counter 25%", 60, 25, ocv_at(25), false);
	/* What a unit of each had after an hour of it, 2026-12-24 */
	if (!strcmp(BOARD, "mlp1"))
		power_on("a unit's: saved 64%, counter 96%, 4.164 V", 63.5, 95.7, 4164000, false);
	else
		power_on("a unit's: saved 57%, counter 89%, 4.190 V", 56.9, 89.1, 4190000, false);
	/* On a unit whose calibration makes a register of 0 a voltage below zero */
	low_calibration(true);
	power_on("a calibration of -28 mV, power-on, saved and counter 60%", 60, 60, ocv_at(60), false);
	power_on("the same, charged while off, on the charger still", 20, 90, ocv_at(90) + 80000, true);
	pack(60);
	set16(0x6b, 0);
	got = boot();
	result(near(got, 60, 1), "the same, PWRON_VOL 0: reads %d%%", got);
	low_calibration(false);
	pack(90);
	counter(25);
	saved(25000);
	voltage(15000);
	got = boot();
	result(near(got, 90, 1), "charged while off, seen by neither (25%%), no voltage yet: reads %d%%", got);
	pack(25);
	charger(true, 2);
	voltage(ocv_at(60));
	got = boot();
	result(near(got, 25, 1), "25%% on the charger, voltage up to 60%%'s: reads %d%%", got);
	pack(0);
	pmic.r[0x57] = 0x10;
	set16(0x6b, raw_of(ocv_at(55)));
	counter(0);
	got = boot();
	result(near(got, 55, 1), "a battery never seen, 55%% by its voltage: reads %d%%", got);

	/*
	 * Drained while off with nothing in the PMIC to say so but the voltage,
	 * which is low under load anyway: read too high until the next rest.
	 */
	pack(100);
	voltage(ocv_at(70) - SAGS);
	set16(0x6b, raw_of(ocv_at(70)));
	was = boot();
	suspend();
	rested(ocv_at(70), false);
	resume();
	got = look();
	result(near(got, 70, 1), "drained to 70%% while off, counter and saved 100%%: reads %d%%, after a sleep %d%%", was, got);

	/* Power-off: what stays in the PMIC, and the bit for its system voltage */
	pack(50);
	boot();
	result(!(pmic.r[0xe6] & 0x80) && (pmic.r[0xe6] & 0x40),
	       "SYS_CAN_SD cleared, the charger still enabled (0xe6 %02x)", pmic.r[0xe6]);

	/* A full charge */
	pack(92);
	charger(true, 2);
	boot();
	charger(true, 4);
	monitor_queued = true;
	got = look();
	result(got == 100 && near(counter_now(), 100, 0.5), "charge finished at 92%%: reads %d%%, counter %.1f%%", got, counter_now());
	suspend();
	counter(93);
	resume();
	got = look();
	result(got == 100, "still full after a sleep that lost 7%% of the count: reads %d%%", got);

	/* Sleep, off the charger */
	pack(60);
	boot();
	was = pmic.transfers;
	suspend();
	i = pmic.transfers - was;
	was = pmic.transfers;
	resume();
	result(i <= 3 && pmic.transfers == was, "PMIC transfers: %d in suspend, %d in resume", i, pmic.transfers - was);
	look();
	suspend();
	counter(75);
	rested(ocv_at(58), false);
	counter(59); /* no charge: the counter didn't go up over the sleep */
	resume();
	got = look();
	result(near(got, 59, 1), "slept, rested 58%%, counter 59%%: reads %d%% (within 5, left alone)", got);

	pack(60);
	boot();
	suspend();
	counter(40);
	rested(ocv_at(58), false);
	resume();
	got = look();
	result(near(got, 58, 1) && near(counter_now(), 58, 1.1) && near(saved_now(), 58000, 1100),
	       "slept, rested 58%%, counter fell to 40%%: reads %d%%, counter %.1f%%", got, counter_now());

	pack(60);
	boot();
	suspend();
	counter(59);
	rested(ocv_at(20), false);
	resume();
	got = look();
	result(near(got, 20, 1), "slept long, rested 20%%, counter says 59%%: reads %d%%", got);

	pack(60);
	boot();
	suspend();
	counter(57);
	resume();
	got = look();
	result(near(got, 57, 1), "slept too short for a rested voltage, counter 57%%: reads %d%%", got);

	pack(60);
	boot();
	rested(ocv_at(30), false);
	suspend();
	counter(59);
	resume();
	got = look();
	result(near(got, 59, 1), "a rested voltage from before the sleep isn't used: reads %d%%", got);

	pack(60);
	boot();
	suspend();
	counter(50);
	rested(ocv_at(58), false);
	for (i = 0; i < 5; i++) {
		resume();
		suspend();
	}
	resume();
	got = look();
	result(near(got, 58, 1), "woken 5 times and back asleep before the monitor ran: reads %d%%", got);

	pack(60);
	boot();
	suspend();
	counter(50);
	rested(MAX_UV + 20000, false);
	resume();
	got = look();
	result(near(got, 50, 1), "a rested voltage above the table's range isn't used: reads %d%%", got);

	/* Sleep, with a charge in it */
	pack(40);
	boot();
	suspend();
	rested(ocv_at(39), false);
	counter(85);
	voltage(ocv_at(85) - SAGS);
	resume();
	got = look();
	result(near(got, 85, 1), "rested at 39%%, then charged and unplugged asleep: reads %d%%", got);

	pack(40);
	boot();
	suspend();
	rested(ocv_at(39), false);
	counter(41); /* it may miss most of a charge */
	charger(true, 2);
	resume();
	got = look();
	plug(true, 2);
	got = look();
	result(near(got, 41, 1), "rested at 39%%, charging at the wake: reads %d%%, the counter's", got);

	pack(40);
	charger(true, 2);
	voltage(ocv_at(40) + 80000);
	boot();
	suspend();
	counter(60);
	rested(ocv_at(50), false);
	charger(false, 0);
	resume();
	got = look();
	result(near(got, 60, 1), "on the charger at the suspend, unplugged asleep: reads %d%%, the counter's", got);

	/* Awake */
	pack(60);
	boot();
	counter(59);
	rested(ocv_at(45), true);
	monitor_queued = true;
	got = look();
	result(near(got, 45, 1), "awake and at rest at 45%%, counter 59%%: reads %d%%", got);

	/* A pair counts once: the PMIC can say "at rest" before it has a new one */
	pack(40);
	boot();
	suspend();
	counter(39);
	rested(ocv_at(39), false);
	resume();
	look();
	plug(true, 2);
	look();
	counter(99);
	voltage(ocv_at(99) + 60000);
	charger(true, 4);
	monitor_queued = true;
	was = look();
	pmic.r[0x57] |= 2;
	monitor_queued = true;
	got = look();
	result(was == 100 && got == 100 && saved_now() >= 99900,
	       "rested at 39%% asleep, charged to %d%% awake, at rest: reads %d%%, saves %d", was, got, saved_now());

	pack(50);
	boot();
	rested(ocv_at(50), false); /* the load came back before the monitor looked */
	monitor_queued = true;
	look();
	counter(80);
	pmic.r[0x57] |= 2;
	monitor_queued = true;
	got = look();
	result(near(got, 80, 1), "rested at 50%% awake, then charged to 80%%, at rest: reads %d%%", got);
	rested(ocv_at(55), true);
	monitor_queued = true;
	got = look();
	result(near(got, 55, 1), "and the new pair, 55%%, is taken: reads %d%%", got);

	/* A rested voltage a little off: a good counter stays, at every percentage */
	for (i = 0, was = 0, got = 0; i <= 200; i++) {
		int pct = i / 2, off = i % 2 ? 5000 : -5000;

		pack(pct);
		boot();
		suspend();
		rested(ocv_at(pct) + off, false);
		resume();
		if (abs(look() - pct) > abs(got - was))
			was = pct, got = percent();
	}
	result(abs(got - was) <= 1, "rested voltages 5 mV off, 0 to 100%%: a good counter kept (worst: %d%% read %d%%)", was, got);

	/* Down to empty: no jump, and 0% only at the end */
	pack(100);
	boot();
	for (i = 1000, was = 100, got = 100; i >= 0; i--) {
		counter(i / 10.0);
		voltage(ocv_at(i / 10.0) - SAGS);
		monitor_queued = true;
		if (abs(look() - was) > 1 || (percent() == 0 && i > 6))
			got = -i;
		was = percent();
	}
	result(got == 100 && was == 0, "drained: every percent in turn, 0%% at the end");

	printf("%s: %d passed, %d failed\n\n", BOARD, passed, failed);
	return failed != 0;
}
