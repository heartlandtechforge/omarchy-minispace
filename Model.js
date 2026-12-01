.pragma library

// Pure helpers for MiniSpace: snapshot parsing, percentage math, and the
// formatting the bar label and popup share. Same shape as other Omarchy
// system-monitor plugins' Model.js (tab-separated "key<TAB>value" lines),
// so it loads the same way in Quickshell and in plain node for testing.

function clamp(value, low, high) {
  return Math.max(low, Math.min(high, value))
}

function num(value) {
  // Number(null) is 0; a missing field must stay unknown rather than zero.
  if (value === null || value === undefined || value === "") return NaN
  var n = Number(value)
  return isFinite(n) ? n : NaN
}

function parseSnapshot(raw) {
  var out = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line === "") continue
    var parts = line.split("\t")
    if (parts.length >= 2) out[parts[0]] = parts.slice(1).join("\t")
  }
  return out
}

// Parses "key<TAB>label<TAB>wattsLabel<TAB>maxHz<TAB>wattsNum" rows emitted
// by `minispace-mode.sh list`. Profiles are user-defined (profiles.json),
// so there's no fixed set of keys to normalize against - whatever the
// state file says is just looked up against whatever the list returns.
function parseProfiles(raw) {
  var out = []
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line === "") continue
    var parts = line.split("\t")
    if (parts.length < 5) continue
    out.push({
      key: parts[0],
      label: parts[1],
      wattsLabel: parts[2],
      maxHz: num(parts[3]),
      watts: num(parts[4]),
      // 6th field (EC fan mode 1-3) is optional for older mode scripts.
      ecMode: parts.length > 5 ? num(parts[5]) : NaN
    })
  }
  return out
}

function findProfile(profiles, key) {
  if (!profiles) return null
  for (var i = 0; i < profiles.length; i++) {
    if (profiles[i].key === key) return profiles[i]
  }
  return null
}

// One icon per rough power tier so a custom profile added to profiles.json
// still gets a sensible glyph without needing a lookup table keyed by name.
function profileIcon(watts) {
  if (!isFinite(watts)) return "󰾅"
  if (watts <= 15) return "󰾆"
  if (watts <= 28) return "󰾅"
  return "󰓅"
}

// Busy fraction between two /proc/stat samples; -1 until a delta exists.
function cpuPercent(prev, next) {
  if (!prev || !next) return -1
  var dTotal = num(next.cpu_total) - num(prev.cpu_total)
  var dIdle = num(next.cpu_idle) - num(prev.cpu_idle)
  if (!(dTotal > 0) || !isFinite(dIdle)) return -1
  return clamp(100 * (1 - dIdle / dTotal), 0, 100)
}

function ratioPercent(used, total) {
  used = num(used)
  total = num(total)
  if (!(total > 0) || !isFinite(used)) return -1
  return clamp(100 * used / total, 0, 100)
}

function memPercent(s) {
  if (!s) return -1
  return ratioPercent(num(s.mem_total_kb) - num(s.mem_avail_kb), s.mem_total_kb)
}

function diskPercent(s) {
  if (!s) return -1
  return ratioPercent(s.disk_used_kb, s.disk_total_kb)
}

function batteryPercent(s) {
  if (!s || s.battery_percent === undefined) return -1
  var n = num(s.battery_percent)
  return isFinite(n) ? clamp(n, 0, 100) : -1
}

function hasBattery(s) {
  return !!s && s.battery_percent !== undefined && s.battery_percent !== ""
}

function cpuTemp(s) {
  if (!s || s.cpu_temp_c === undefined) return NaN
  return num(s.cpu_temp_c)
}

function fanRpm(s) {
  if (!s || s.fan_rpm === undefined) return NaN
  return num(s.fan_rpm)
}

function hasFan(s) {
  return !!s && isFinite(fanRpm(s))
}

function brightnessPercent(s) {
  if (!s || s.brightness_percent === undefined) return NaN
  return num(s.brightness_percent)
}

function formatKb(kb) {
  var n = num(kb)
  if (!isFinite(n)) return "—"
  var gb = n / 1024 / 1024
  if (gb >= 100) return Math.round(gb) + " GB"
  if (gb >= 1) return gb.toFixed(1) + " GB"
  return Math.round(n / 1024) + " MB"
}

function formatPercent(value) {
  var n = num(value)
  return isFinite(n) && n >= 0 ? Math.round(n) + "%" : "—"
}

function formatTemp(value) {
  var n = num(value)
  return isFinite(n) ? Math.round(n) + "°C" : "—"
}

// "CPU Tctl:43.1,GPU edge:41.0,SSD:33.9" -> [{ label, celsius }], in the
// order the stats script emitted. Bad or empty entries are skipped and the
// list is capped, so odd sensor output can't flood the panel.
function parseTemps(s) {
  var out = []
  if (!s || !s.temps) return out
  var items = String(s.temps).split(",")
  for (var i = 0; i < items.length && out.length < 12; i++) {
    var idx = items[i].lastIndexOf(":")
    if (idx <= 0) continue
    var label = items[i].slice(0, idx).trim().slice(0, 24)
    var c = num(items[i].slice(idx + 1))
    if (label === "" || !isFinite(c)) continue
    out.push({ label: label, celsius: c })
  }
  return out
}

function formatRpm(value) {
  var n = num(value)
  return isFinite(n) ? Math.round(n) + " rpm" : "—"
}

function formatMhz(value) {
  var n = num(value)
  if (!isFinite(n)) return "—"
  return n >= 1000 ? (n / 1000).toFixed(2) + " GHz" : Math.round(n) + " MHz"
}

function formatUptime(seconds) {
  var n = num(seconds)
  if (!isFinite(n) || n < 0) return "—"
  var days = Math.floor(n / 86400)
  var hours = Math.floor((n % 86400) / 3600)
  var minutes = Math.floor((n % 3600) / 60)
  if (days > 0) return days + "d " + hours + "h"
  if (hours > 0) return hours + "h " + minutes + "m"
  return minutes + "m"
}

// Battery temperature (C) from the TEMPERATURES list, or NaN if the fan
// service isn't publishing it.
function batteryTemp(s) {
  var temps = parseTemps(s)
  for (var i = 0; i < temps.length; i++)
    if (temps[i].label === "Battery") return temps[i].celsius
  return NaN
}

// e.g. "Boost · CPU 42°C · Battery 99% 36°C"
function tooltip(profile, cpuTempValue, hasBatteryValue, batteryPercentValue, batteryTempValue) {
  var parts = [profile ? profile.label : "MiniSpace"]
  if (isFinite(cpuTempValue)) parts.push("CPU " + formatTemp(cpuTempValue))
  if (hasBatteryValue) {
    var batt = "Battery " + formatPercent(batteryPercentValue)
    if (isFinite(num(batteryTempValue))) batt += " " + formatTemp(batteryTempValue)
    parts.push(batt)
  }
  return parts.join(" · ")
}
