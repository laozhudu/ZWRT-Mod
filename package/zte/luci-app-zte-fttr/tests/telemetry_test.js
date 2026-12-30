// SPDX-License-Identifier: GPL-2.0-only
// node tests/telemetry_test.js
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const source = file => fs.readFileSync(path.join(__dirname, '../htdocs/luci-static/resources', file), 'utf8');
const baseclass = { extend: o => o };
const rpc = { declare: () => () => {} };
const document = {
	createElementNS: () => ({
		children: [],
		setAttribute() {},
		appendChild(node) { this.children.push(node); }
	}),
	createTextNode: s => s
};
const api = new Function('baseclass', 'rpc', 'document', source('zte-fttr/api.js'))(baseclass, rpc, document);
const text = n => typeof n === 'string' ? n : n.children.map(text).join(' ');

for (const absent of [undefined, null, ' ', false, NaN]) {
	assert.equal(api.validDbm(absent), false);
	assert.equal(api.fmtDbm(absent, true), '暂无读数');
	assert.equal(api.fmtDbm(absent, false), '--');
	assert.equal(api.rxPowerStatus(absent).tone, 'muted');
}
assert.equal(api.fmtDbm(-40, true), '无光');
assert.equal(api.fmtDbm(null, true, true), '无光');
assert.equal(api.fmtDbm(0, true), '0.00 dBm');
assert.equal(api.fmtDbm('-18.5', true), '-18.50 dBm');

const data = { config: { enabled: true, hw_upstream: true },
	olt: { is_fpga132: true, hw_upstream_error: 'no_driver' } };
const topology = () => text(api.renderTopologySvg(data));
assert.match(topology(), /ZX279132 FPGA/);
assert.match(topology(), /转发状态未知/);
assert.match(api.upstreamPath(data).text, /未知/);
assert.doesNotMatch(api.upstreamPath(data).text, /CPU|NPU/);
data.olt.hw_upstream_active = false;
data.olt.hw_upstream_error = 'unsupported';
assert.match(api.upstreamPath(data).text, /CPU/);
assert.doesNotMatch(api.upstreamPath(data).text, /RX hash/);
data.olt.hw_upstream_active = true;
assert.match(topology(), /NPU 硬件转发/);
assert.equal(api.upstreamPath(data).tone, 'ok');
data.config.enabled = false;
assert.match(topology(), /下行已关/);
assert.equal(api.upstreamPath(data).text, '下行已关');
console.log('PASS FTTR optical samples, FPGA topology and observed upstream state');
