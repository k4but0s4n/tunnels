// Tests for the bar plugin's Model.js (plain JavaScript, run with Node):
//   node linux/tests/model.test.js
const fs = require('fs')
const src = fs.readFileSync(require('path').join(__dirname, '../omarchy-plugin/Model.js'), 'utf8').replace('.pragma library', '')
const M = {}; new Function('M', src + '\nM.duration=duration;M.statusText=statusText;M.summary=summary;M.tooltip=tooltip;M.anyActive=anyActive;M.readable=readable;M.contrast=contrast')(M)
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
const bg = {r:0.102,g:0.106,b:0.149}, fg = {r:0.663,g:0.694,b:0.839}, yellow = {r:0.878,g:0.686,b:0.408}, accent = {r:0.478,g:0.635,b:0.969}
eq(M.readable(yellow, accent, bg, fg), yellow)                          // a theme yellow is kept
eq(M.readable(undefined, accent, bg, fg), accent)                       // no Color.warning: accent
eq(M.readable({r:0,g:0,b:0}, accent, bg, fg), fg)                       // black on a dark panel: foreground
eq(M.readable(undefined, undefined, bg, fg), fg)
console.log(process.exitCode ? 'model tests failed' : 'model tests passed')
