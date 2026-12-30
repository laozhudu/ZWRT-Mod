// SPDX-License-Identifier: GPL-2.0-only
// node tests/bridge_status_test.js
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../htdocs/luci-static/resources/view/zte-pon/status.js'), 'utf8');
const E = (tag, attrs, children) => [children].flat(Infinity).join('|');
const api = {
	flagOn: v => v === 1 || v === true || v === '1',
	pill: (tone, s) => s,
	fmtNum: String,
	fmtBytes: n => n + 'B'
};
String.prototype.format = function(...args) {
	return this.replace(/%[sd]/g, () => args.shift());
};
const status = new Function('view', 'rpc', '_', 'E', 'api', source)(
	{ extend: o => o }, { declare: () => () => {} }, s => s, E, api);
const active = { enabled: true, joined: true, hw_bridge: null };
const slot = { bridge: 'br-lan', pon_ifname: 'pon', tx_mon_slot: -1, rx_mon_slot: -1,
	gem_id: 0, usch_qid: 0, fdb_hw_active: 2, fdb_learned: 3 };
const state = { fttr_slave: active, l2br: { supported: true, ppu_armed: true, slots: [slot],
	fdb_hw_programmed: 2, fdb_cache_used: 3, pon_sta_rx_pkts: 987654, pon_sta_tx_pkts: 123456 } };
const card = status.buildL2BridgeCard(state);
assert.match(card, /PPU firmware loaded/);
assert.match(card, /HW FDB: 2 \/ 3/);
assert.doesNotMatch(card, /987654|123456|0 \/ Q0/);
assert.match(status.buildFttrSlaveCard(state), /Not reported/);
assert.doesNotMatch(status.buildFttrSlaveCard(state), /NPU Active|Pending \/ Software/);
active.hw_bridge = false;
assert.match(status.buildFttrSlaveCard(state), /Pending \/ Software/);
active.hw_bridge = true;
assert.match(status.buildFttrSlaveCard(state), /NPU Active/);
Object.assign(slot, { gem_id: 257, usch_qid: 1, rx_mon_slot: 0, tx_mon_slot: 1,
	drsmt_rx_pkts: 50, drsmt_rx_bytes: 4000, ugem_tx_pkts: 75, ugem_tx_bytes: 6000 });
const detail = status.buildL2BridgeCard(state);
assert.match(detail, /257 \/ Q1/);
assert.match(detail, /50 \(4000B\) \/ 75 \(6000B\)/);
console.log('PASS PON per-slave unknown, bridge FDB totals and per-GEM counters');
