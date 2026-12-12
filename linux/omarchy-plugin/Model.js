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
  case "up": return t.upSince ? "Up · " + duration(now - t.upSince) : "Up"
  case "waiting":
    if (!t.retryAt) return "Waiting"
    var left = duration(t.retryAt - now)
    return t.waitReason === "loginLimit" ? "Waiting " + left : "Retry in " + left
  case "connecting": return "Connecting…"
  case "offline": return "No network"
  case "failed": return "Stopped"
  case "paused": return "Paused"
  default: return t.status || ""
  }
}

// "3 up · 1 paused · 1 stopped"
function summary(tunnels, running) {
  if (!running) return "Not running"
  if (!tunnels || tunnels.length === 0) return "No tunnels yet"
  var up = 0, paused = 0, failed = 0, waiting = 0
  for (var i = 0; i < tunnels.length; i++) {
    var s = tunnels[i].state
    if (s === "up") up++
    else if (s === "paused") paused++
    else if (s === "failed") failed++
    else waiting++
  }
  var parts = []
  if (up > 0 || (paused === 0 && failed === 0 && waiting === 0)) parts.push(up + " up")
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

// Should the whole-list switch read as on?
function anyActive(tunnels) {
  for (var i = 0; i < (tunnels || []).length; i++) if (!tunnels[i].paused) return true
  return false
}
