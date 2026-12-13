// Tests for the bar plugin's Model.js (plain JavaScript, run with Node):
//   node linux/tests/model.test.js
const fs = require('fs')
const src = fs.readFileSync(require('path').join(__dirname, '../omarchy-plugin/Model.js'), 'utf8').replace('.pragma library', '')
const M = {}; new Function('M', src + '\nM.duration=duration;M.statusText=statusText;M.summary=summary;M.tooltip=tooltip;M.anyActive=anyActive;M.readable=readable;M.contrast=contrast;M.sortByGroup=sortByGroup;M.groupHeader=groupHeader;M.groupMembers=groupMembers;M.groupSummary=groupSummary')(M)
const now = 1_800_000_000_000
const eq = (a, b) => { if (a !== b) { console.error('FAIL', JSON.stringify(a), '!=', JSON.stringify(b)); process.exitCode = 1 } }
eq(M.duration(5), '5 s'); eq(M.duration(125), '2 min'); eq(M.duration(8040), '2 h 14 m'); eq(M.duration(3600), '1 h')
eq(M.statusText({state:'up', upSince: now/1000 - 8040}, now), 'Up · 2 h 14 m')
eq(M.statusText({state:'waiting', retryAt: now/1000 + 12, waitReason:'retry'}, now), 'Retry in 12 s')
eq(M.statusText({state:'waiting', retryAt: now/1000 + 360, waitReason:'loginLimit'}, now), 'Waiting 6 min')
eq(M.summary([{state:'up'},{state:'up'},{state:'paused'},{state:'failed'}], true), '2 up · 1 stopped · 1 paused')
eq(M.summary([], true), 'No tunnels yet'); eq(M.summary([], false), 'Not running')
eq(M.summary([{state:'paused'}], true), '1 paused')
eq(M.summary([{state:'up'},{state:'standby'},{state:'standby'}], true), '1 up · 2 ready')
eq(M.summary([{state:'standby'}], true), '1 ready')
eq(M.statusText({state:'standby', status:'Ready · connects when used'}, 0), 'Ready · connects when used')
eq(M.statusText({state:'up', connections:2}, 0), 'Up · 2 open')
eq(M.tooltip([{name:'NAS', state:'failed'}], true, now), 'Tunnels: 1 stopped\nNAS stopped')
eq(M.anyActive([{paused:true},{paused:false}]), true); eq(M.anyActive([{paused:true}]), false)
const bg = {r:0.102,g:0.106,b:0.149}, fg = {r:0.663,g:0.694,b:0.839}, yellow = {r:0.878,g:0.686,b:0.408}, accent = {r:0.478,g:0.635,b:0.969}
eq(M.readable(yellow, accent, bg, fg), yellow)                          // a theme yellow is kept
eq(M.readable(undefined, accent, bg, fg), accent)                       // no Color.warning: accent
eq(M.readable({r:0,g:0,b:0}, accent, bg, fg), fg)                       // black on a dark panel: foreground
eq(M.readable(undefined, undefined, bg, fg), fg)
// Groups: grouped first, in the order each group first appears, then the rest.
const G = [{name:'a'},{name:'b',group:'Work',state:'up'},{name:'c',group:'home'},{name:'d',group:'work',state:'paused'},{name:'e',group:'Home'}]
const sorted = M.sortByGroup(G)
eq(sorted.map(t => t.name).join(), 'b,d,c,e,a')
eq(sorted.map((t, i) => M.groupHeader(sorted, i)).join('|'), 'Work||home||No group')
eq(M.groupHeader([{name:'x'},{name:'y'}], 0), '')                       // nothing grouped: no headers
eq(M.groupMembers(G, 'WORK').length, 2); eq(M.groupMembers(G, '').length, 0)
eq(M.groupSummary(G, 'Work'), '1 of 2 up'); eq(M.groupSummary(G, 'No group'), '0 of 1 up')
console.log(process.exitCode ? 'model tests failed' : 'model tests passed')
