// Tests for the bar plugin's Model.js (plain JavaScript, run with Node):
//   node linux/tests/model.test.js
const fs = require('fs')
const src = fs.readFileSync(require('path').join(__dirname, '../omarchy-plugin/Model.js'), 'utf8').replace('.pragma library', '')
const M = {}; new Function('M', src + '\nM.duration=duration;M.statusText=statusText;M.summary=summary;M.tooltip=tooltip;M.anyActive=anyActive')(M)
const now = 1_800_000_000_000
const eq = (a, b) => { if (a !== b) { console.error('FAIL', JSON.stringify(a), '!=', JSON.stringify(b)); process.exitCode = 1 } }
eq(M.duration(5), '5 s'); eq(M.duration(125), '2 min'); eq(M.duration(8040), '2 h 14 m'); eq(M.duration(3600), '1 h')
eq(M.statusText({state:'up', upSince: now/1000 - 8040}, now), 'Up · 2 h 14 m')
eq(M.statusText({state:'waiting', retryAt: now/1000 + 12, waitReason:'retry'}, now), 'Retry in 12 s')
eq(M.statusText({state:'waiting', retryAt: now/1000 + 360, waitReason:'loginLimit'}, now), 'Waiting 6 min')
eq(M.summary([{state:'up'},{state:'up'},{state:'paused'},{state:'failed'}], true), '2 up · 1 stopped · 1 paused')
eq(M.summary([], true), 'No tunnels yet'); eq(M.summary([], false), 'Not running')
eq(M.summary([{state:'paused'}], true), '1 paused')
eq(M.tooltip([{name:'NAS', state:'failed'}], true, now), 'Tunnels: 1 stopped\nNAS stopped')
eq(M.anyActive([{paused:true},{paused:false}]), true); eq(M.anyActive([{paused:true}]), false)
console.log(process.exitCode ? 'model tests failed' : 'model tests passed')
