.pragma library

// Pure helpers for the Tunnels panel. Kept apart from the QML so they can be
// checked with plain node.

function duration(seconds) {
  var s = Math.max(0, Math.round(seconds))
  if (s < 60) return s + " s"
  var m = Math.floor(s / 60)
  if (m < 60) return m + " min"
  var h = Math.floor(m / 60)
  var rm = m % 60
  if (h < 24) return rm > 0 ? h + " h " + rm + " m" : h + " h"
  var d = Math.floor(h / 24)
  return d + " d " + (h % 24) + " h"
}

// The short status on a row, counted live from the times tunnelsd sent.
function statusText(t, nowMs) {
  if (!t) return ""
  var now = nowMs / 1000
  switch (t.state) {
  case "up":
    var up = t.upSince ? "Up · " + duration(now - t.upSince) : "Up"
    return t.connections > 0 ? up + " · " + t.connections + " open" : up
  case "waiting":
    if (!t.retryAt) return "Waiting"
    var left = duration(t.retryAt - now)
    return t.waitReason === "loginLimit" ? "Waiting " + left : "Retry in " + left
  case "connecting": return "Connecting…"
  case "offline": return "No network"
  case "failed": return "Stopped"
  case "paused": return "Paused"
  // On demand ("Ready · connects when used") or held by a Wi-Fi rule.
  case "standby": return t.status || "Ready"
  default: return t.status || ""
  }
}

// "3 up · 1 paused · 1 stopped"
function summary(tunnels, running) {
  if (!running) return "Not running"
  if (!tunnels || tunnels.length === 0) return "No tunnels yet"
  var up = 0, paused = 0, failed = 0, waiting = 0, ready = 0
  for (var i = 0; i < tunnels.length; i++) {
    var s = tunnels[i].state
    if (s === "up") up++
    else if (s === "paused") paused++
    else if (s === "standby") ready++
    else if (s === "failed") failed++
    else waiting++
  }
  var parts = []
  if (up > 0 || (paused === 0 && failed === 0 && waiting === 0 && ready === 0)) parts.push(up + " up")
  if (ready > 0) parts.push(ready + " ready")
  if (waiting > 0) parts.push(waiting + " retrying")
  // Stopped before paused: when the panel's header cuts the line short, the
  // count that needs attention is the one still showing.
  if (failed > 0) parts.push(failed + " stopped")
  if (paused > 0) parts.push(paused + " paused")
  return parts.join(" · ")
}

// The bar icon's tooltip: the summary, plus the first problem worth knowing.
function tooltip(tunnels, running, nowMs) {
  if (!running) return "Tunnels: the service is not running"
  var line = "Tunnels: " + summary(tunnels, running)
  for (var i = 0; i < tunnels.length; i++) {
    var t = tunnels[i]
    if (t.state === "failed") return line + "\n" + t.name + " stopped"
    if (t.state === "waiting") return line + "\n" + t.name + ": " + statusText(t, nowMs)
  }
  return line
}

// The list in the order the panel shows it: each group where its first
// tunnel stands, then the tunnels in no group. Same order as the Mac panel,
// `tunnels list` and `tunnels ui`.
function sortByGroup(tunnels) {
  var order = [], byKey = {}, loose = []
  for (var i = 0; i < (tunnels || []).length; i++) {
    var t = tunnels[i]
    var g = t.group ? String(t.group).trim() : ""
    if (g === "") { loose.push(t); continue }
    var k = g.toLowerCase()
    if (!(k in byKey)) { byKey[k] = []; order.push(k) }
    byKey[k].push(t)
  }
  var out = []
  for (var j = 0; j < order.length; j++) out = out.concat(byKey[order[j]])
  return out.concat(loose)
}

// The header to draw above row i of a sorted list: the group's name, "No
// group" where the ungrouped tunnels start, or "" for none (no header when
// nothing is grouped).
function groupHeader(tunnels, i) {
  var list = tunnels || []
  if (i < 0 || i >= list.length) return ""
  var any = false
  for (var k = 0; k < list.length; k++) if (list[k].group) { any = true; break }
  if (!any) return ""
  var key = function(t) { return t && t.group ? String(t.group).toLowerCase() : "" }
  if (i > 0 && key(list[i - 1]) === key(list[i])) return ""
  return list[i].group ? String(list[i].group) : "No group"
}

// The tunnels in the same group as t (none when t has no group).
function groupMembers(tunnels, group) {
  if (!group) return []
  var k = String(group).toLowerCase()
  return (tunnels || []).filter(function(t) { return t.group && String(t.group).toLowerCase() === k })
}

// "2 of 3 up"
function groupSummary(tunnels, group) {
  var m = group === "No group" ? (tunnels || []).filter(function(t) { return !t.group }) : groupMembers(tunnels, group)
  var up = m.filter(function(t) { return t.state === "up" }).length
  return up + " of " + m.length + " up"
}

// Should the whole-list switch read as on?
function anyActive(tunnels) {
  for (var i = 0; i < (tunnels || []).length; i++) if (!tunnels[i].paused) return true
  return false
}

// A theme colour that is safe to draw text in. Older Omarchy builds have no
// Color.warning, which QML turns into black, so a missing colour falls back,
// and any colour too close to the panel background (like black on a dark
// theme) gives way to the foreground.
function readable(c, fallback, background, foreground) {
  var pick = valid(c) ? c : (valid(fallback) ? fallback : foreground)
  if (valid(background) && valid(pick) && contrast(pick, background) < 2.2) return foreground
  return pick
}

function valid(c) {
  return c !== undefined && c !== null && typeof c === "object" && typeof c.r === "number"
}

function luminance(c) {
  function ch(v) { return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4) }
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b)
}

function contrast(a, b) {
  var la = luminance(a), lb = luminance(b)
  return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05)
}
