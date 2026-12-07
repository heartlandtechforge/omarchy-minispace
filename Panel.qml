import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Bar button showing the active power/refresh profile, with a popup for
// switching between any number of user-defined profiles (ryzenadj +
// amd-pstate TDP, paired with a target display refresh rate per profile -
// see profiles.json), plus live CPU/memory/disk/battery meters and
// brightness. This is the Omarchy-native stand-in for Minisforum Space's
// thermal-mode switcher and device dashboard (see README.md for exactly
// what is and isn't reproduced, and why).
Panel {
  id: root
  moduleName: "heartlandtechforge.minispace"
  ipcTarget: "heartlandtechforge.minispace"
  manageIpc: false

  property var snapshot: null
  property var previous: null
  property real cpu: -1
  property bool busy: false
  property string lastError: ""
  property bool cursorActive: false
  property int cursorIndex: 0
  property var profiles: []

  readonly property bool showLabel: setting("showLabel", true) === true
  readonly property int refreshIntervalSec: Math.max(1, Math.round(Number(setting("refreshIntervalSec", 3)) || 3))
  readonly property int tctlTemp: Math.max(70, Math.round(Number(setting("tctlTemp", 95)) || 95))
  readonly property bool switchRefreshRate: setting("switchRefreshRate", true) === true

  readonly property string statsScript: String(Qt.resolvedUrl("minispace-stats.sh")).replace(/^file:\/\//, "")
  readonly property string modeScript: String(Qt.resolvedUrl("minispace-mode.sh")).replace(/^file:\/\//, "")
  readonly property string brightnessScript: String(Qt.resolvedUrl("minispace-brightness.sh")).replace(/^file:\/\//, "")
  readonly property string fanScript: String(Qt.resolvedUrl("minispace-fan.sh")).replace(/^file:\/\//, "")

  // EC fan/thermal modes (Minisforum Space's setThermalMode values). The
  // fan follows each mode's temperature curve. The stock app's rpm figures
  // (2800/3800/4200) undersell it: Max measured ~6800 rpm at 90C on a V3.
  readonly property var fanModes: [
    { mode: 1, label: "Quiet", icon: "󰈐", tooltip: "Power-saving fan curve (quietest)" },
    { mode: 2, label: "Balanced", icon: "󰈐", tooltip: "Balanced fan curve" },
    { mode: 3, label: "Max", icon: "󰈐", tooltip: "Performance fan curve · full speed when hot (~6800 rpm measured)" }
  ]
  property bool fanBusy: false
  readonly property int ecMode: loaded ? (Number(snapshot.ec_mode) || 0) : 0
  readonly property bool hasFanControl: ecMode > 0

  readonly property string refreshScript: String(Qt.resolvedUrl("minispace-refresh.sh")).replace(/^file:\/\//, "")
  property bool refreshBusy: false
  // Actual current rate of the focused monitor, and the rates its current
  // resolution supports (60 and 165 on the V3), as reported by Hyprland.
  readonly property int refreshHz: loaded ? (Math.round(Number(snapshot.refresh_hz)) || 0) : 0
  readonly property var refreshModes: {
    var out = []
    var raw = loaded ? String(snapshot.refresh_modes || "") : ""
    var parts = raw.split(",")
    for (var i = 0; i < parts.length; i++) {
      var hz = Math.round(Number(parts[i]))
      if (hz > 0 && out.indexOf(hz) < 0) out.push(hz)
    }
    return out
  }

  // One-line confirmation of what the last profile switch applied.
  property string statusText: ""
  property string noteText: ""
  property string pendingProfileKey: ""

  function fanModeLabel(mode) {
    for (var i = 0; i < fanModes.length; i++)
      if (fanModes[i].mode === mode) return fanModes[i].label
    return ""
  }

  function hzLabel(hz) {
    return hz > 0 ? hz + "Hz" : ""
  }

  function profileSummary(p) {
    if (!p) return ""
    var bits = [p.label, p.wattsLabel]
    if (p.maxHz > 0) bits.push(hzLabel(p.maxHz))
    var fan = fanModeLabel(p.ecMode)
    if (fan !== "" && hasFanControl) bits.push(fan + " fan")
    return bits.join(" · ")
  }

  readonly property bool loaded: snapshot !== null
  readonly property string mode: loaded ? String(snapshot.mode || "balanced") : "balanced"
  readonly property var currentProfile: Model.findProfile(root.profiles, root.mode)
    || (root.profiles.length > 0 ? root.profiles[0] : null)
  readonly property real memPercent: Model.memPercent(snapshot)
  readonly property real diskPercent: Model.diskPercent(snapshot)
  readonly property real batteryPercent: Model.batteryPercent(snapshot)
  readonly property bool hasBattery: Model.hasBattery(snapshot)
  readonly property real cpuTemp: Model.cpuTemp(snapshot)
  readonly property var temperatures: Model.parseTemps(snapshot)
  readonly property bool hasFan: Model.hasFan(snapshot)
  readonly property real fanRpm: Model.fanRpm(snapshot)
  readonly property real brightness: Model.brightnessPercent(snapshot)

  readonly property string barIcon: Model.profileIcon(currentProfile ? currentProfile.watts : NaN)
  readonly property string barText: showLabel && !vertical
    ? barIcon + " " + (currentProfile ? currentProfile.label : "—")
    : barIcon
  readonly property bool vertical: bar ? bar.vertical : false
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property bool hasBrightness: isFinite(brightness)
  readonly property bool fanSupported: loaded && snapshot.fan_supported === "1"
  readonly property bool showFanSection: fanSupported || hasFanControl

  // Empty without a backlight, which also leaves nothing for the keyboard
  // cursor to move between.
  readonly property var actions: !hasBrightness ? [] : [
    { label: "Dimmer", icon: "󰛩", tooltip: "Brightness -10%", run: function() { root.nudgeBrightness(-10) } },
    { label: "Brighter", icon: "󰛨", tooltip: "Brightness +10%", run: function() { root.nudgeBrightness(10) } }
  ]

  function refresh() {
    if (!statsProc.running) statsProc.running = true
  }

  function loadProfiles() {
    if (!profilesProc.running) profilesProc.running = true
  }

  function applySnapshot(raw) {
    var next = Model.parseSnapshot(raw)
    if (next.cpu_total === undefined) return
    var pct = Model.cpuPercent(snapshot, next)
    previous = snapshot
    snapshot = next
    if (pct >= 0) cpu = pct
  }

  function setMode(key) {
    if (busy) return
    busy = true
    lastError = ""
    statusText = ""
    noteText = ""
    pendingProfileKey = key
    modeProc.command = [root.modeScript, "set", key, String(root.tctlTemp), root.switchRefreshRate ? "1" : "0"]
    modeProc.running = true
  }

  function setRefresh(hz) {
    if (refreshBusy || root.refreshModes.indexOf(hz) < 0) return
    refreshBusy = true
    lastError = ""
    refreshProc.command = [root.refreshScript, "set", String(hz)]
    refreshProc.running = true
  }

  function setFanMode(mode) {
    if (fanBusy || [1, 2, 3].indexOf(mode) < 0) return
    fanBusy = true
    lastError = ""
    fanProc.command = [root.fanScript, "set", String(mode)]
    fanProc.running = true
  }

  function nudgeBrightness(delta) {
    var current = Model.brightnessPercent(root.snapshot)
    if (!isFinite(current)) current = 50
    var target = Math.max(1, Math.min(100, Math.round(current + delta)))
    brightnessProc.command = [root.brightnessScript, "set", String(target)]
    brightnessProc.running = true
  }

  function moveCursor(delta) {
    if (actions.length === 0) return
    if (!cursorActive) { cursorActive = true; return }
    var n = actions.length
    cursorIndex = ((cursorIndex + delta) % n + n) % n
  }

  function activateCursor() {
    if (!cursorActive) return
    var action = actions[cursorIndex]
    if (action) action.run()
  }

  IpcHandler {
    target: "heartlandtechforge.minispace"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): void { root.refresh() }
    function setMode(key: string): void { root.setMode(key) }
    function setFanMode(mode: int): void { root.setFanMode(mode) }
    function setRefresh(hz: int): void { root.setRefresh(hz) }
    function version(): string { return "0.10.0" }
  }

  Component.onCompleted: loadProfiles()

  onOpenedChanged: {
    if (opened) {
      refresh()
      loadProfiles()
      cursorActive = false
      cursorIndex = 0
    }
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Process {
    id: statsProc
    command: [root.statsScript]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applySnapshot(text) }
  }

  Process {
    id: profilesProc
    command: [root.modeScript, "list"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.profiles = Model.parseProfiles(text) }
  }

  Process {
    id: modeProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.busy = false
        // The script echoes the profile key only when the switch succeeded.
        if (String(text).trim() === root.pendingProfileKey) {
          var p = Model.findProfile(root.profiles, root.pendingProfileKey)
          root.statusText = p ? "Switched to " + root.profileSummary(p) : ""
        }
        root.refresh()
      }
    }
    // "note:" lines are information; anything else on stderr is an error.
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var notes = [], errors = []
        String(text || "").split("\n").forEach(function(line) {
          if (line.indexOf("note:") === 0) notes.push(line)
          else if (line !== "") errors.push(line)
        })
        root.noteText = notes.join("\n")
        if (errors.length > 0) root.lastError = errors.join("\n")
      }
    }
  }

  Process {
    id: refreshProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.refreshBusy = false
        root.refresh()
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: { if (text && text.length > 0) root.lastError = text }
    }
  }

  Process {
    id: fanProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.fanBusy = false
        root.refresh()
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: { if (text && text.length > 0) root.lastError = text }
    }
  }

  Process {
    id: brightnessProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.refresh() }
  }

  Timer {
    interval: (root.opened ? 1 : root.refreshIntervalSec) * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    interval: 600
    running: root.loaded && root.cpu < 0
    repeat: false
    onTriggered: root.refresh()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barText
    active: isFinite(root.cpuTemp) && root.cpuTemp >= 90
    fontSize: Style.font.body
    horizontalMargin: root.showLabel && !root.vertical ? 8.75 : 6
    fixedWidth: root.showLabel && !root.vertical ? -1 : Style.bar.iconSlot
    tooltipText: root.opened ? "" : Model.tooltip(root.currentProfile, root.cpuTemp, root.hasBattery, root.batteryPercent, Model.batteryTemp(root.snapshot))

    onPressed: function(b) {
      if (b === Qt.MiddleButton) root.refresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { root.moveCursor(dx !== 0 ? dx : dy) }
      onActivateRequested: root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------- Hero: icon · title/status · headline temp ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroValue.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: root.barIcon
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: heroValue.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              text: "MiniSpace"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }

            Text {
              textFormat: Text.PlainText
              text: (root.currentProfile
                ? root.currentProfile.label + " · " + root.currentProfile.wattsLabel
                  + (root.refreshHz > 0 ? " · " + root.hzLabel(root.refreshHz) : "")
                  + (root.busy ? " · SWITCHING" : "")
                : "COLLECTING").toUpperCase()
              color: Qt.darker(root.foreground, 1.4)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }

          Text {
            id: heroValue
            textFormat: Text.PlainText
            text: Model.formatTemp(root.cpuTemp)
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.displayLarge
            font.bold: true
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        // ---------- Power/refresh-rate profile switcher ----------
        // Profiles come from profiles.json (or ~/.config/minispace/profiles.json
        // if present) via `minispace-mode.sh list`, so this grid has whatever
        // profiles are actually defined - not a fixed count.
        Grid {
          id: profileGrid
          width: parent.width
          columns: 2
          columnSpacing: Style.space(6)
          rowSpacing: Style.space(6)

          readonly property real cellWidth: (width - columnSpacing) / 2
          readonly property real cellHeight: Style.spacing.controlHeight + Style.space(10)

          Repeater {
            model: root.profiles

            Button {
              required property var modelData
              width: profileGrid.cellWidth
              height: profileGrid.cellHeight
              iconText: Model.profileIcon(modelData.watts)
              iconSize: Style.font.title
              // Show the refresh rate each profile switches the screen to, or
              // its power limit when it leaves the screen alone.
              text: modelData.label + " · " + (modelData.maxHz > 0 ? root.hzLabel(modelData.maxHz) : modelData.wattsLabel)
              tooltipText: "Switches to " + root.profileSummary(modelData)
              fontSize: Style.font.bodySmall
              foreground: root.foreground
              fontFamily: root.fontFamily
              horizontalPadding: Style.spacing.controlPaddingX
              verticalPadding: Style.spacing.controlPaddingY
              bordered: true
              active: root.mode === modelData.key
              enabled: !root.busy
              onClicked: root.setMode(modelData.key)
            }
          }
        }

        Text {
          visible: root.profiles.length === 0
          width: parent.width
          textFormat: Text.PlainText
          text: "Loading profiles…"
          color: root.foreground
          opacity: 0.6
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        Text {
          visible: root.statusText !== "" && root.lastError === ""
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: root.statusText
          color: root.foreground
          opacity: 0.75
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Text {
          visible: root.noteText !== "" && root.lastError === ""
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: root.noteText
          color: root.foreground
          opacity: 0.6
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Text {
          visible: root.lastError !== ""
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: root.lastError
          color: Commons.Color.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        // ---------- Meters ----------
        Column {
          width: parent.width
          spacing: Style.space(10)

          Meter {
            label: "CPU"
            detail: root.loaded ? Model.formatMhz(root.snapshot.cpu_mhz) + " · " + (root.snapshot.cpu_count || "?") + " cores" : ""
            level: root.cpu
          }
          Meter {
            label: "Memory"
            detail: root.loaded
              ? Model.formatKb(Number(root.snapshot.mem_total_kb) - Number(root.snapshot.mem_avail_kb)) + " / " + Model.formatKb(root.snapshot.mem_total_kb)
              : ""
            level: root.memPercent
          }
          Meter {
            label: "Disk /"
            detail: root.loaded ? Model.formatKb(root.snapshot.disk_used_kb) + " / " + Model.formatKb(root.snapshot.disk_total_kb) : ""
            level: root.diskPercent
          }
          Meter {
            visible: root.hasBattery
            label: "Battery"
            detail: root.loaded ? String(root.snapshot.battery_status || "") : ""
            level: root.batteryPercent
          }
        }

        // ---------- Sensors ----------
        PanelSeparator { foreground: root.foreground }

        Row {
          width: parent.width
          spacing: Style.space(20)

          Column {
            width: (parent.width - parent.spacing) / 2
            spacing: Style.spacing.labelGap
            InfoPair { label: "CPU temp"; value: Model.formatTemp(root.cpuTemp) }
            InfoPair { visible: root.hasFan || root.fanSupported; label: "Fan"; value: root.hasFan ? Model.formatRpm(root.fanRpm) : "needs fan service" }
          }

          Column {
            width: (parent.width - parent.spacing) / 2
            spacing: Style.spacing.labelGap
            InfoPair { visible: root.hasBrightness; label: "Brightness"; value: root.hasBrightness ? Math.round(root.brightness) + "%" : "—" }
            InfoPair { label: "Refresh"; value: root.refreshHz > 0 ? root.hzLabel(root.refreshHz) : "—" }
          }
        }

        // ---------- All temperature sensors ----------
        // Whatever hwmon reports (CPU, GPU, SSD, Wi-Fi, System on the V3),
        // two per row, in the order minispace-stats.sh emits them.
        Column {
          width: parent.width
          spacing: Style.space(6)
          visible: root.temperatures.length > 0

          PanelSectionHeader {
            text: "TEMPERATURES"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Grid {
            id: tempGrid
            width: parent.width
            columns: 2
            columnSpacing: Style.space(20)
            rowSpacing: Style.spacing.labelGap

            Repeater {
              model: root.temperatures

              InfoPair {
                required property var modelData
                width: (tempGrid.width - tempGrid.columnSpacing) / 2
                label: modelData.label
                value: Model.formatTemp(modelData.celsius)
              }
            }
          }
        }

        // ---------- Display refresh rate ----------
        // Manual override; the next profile switch applies that profile's
        // own rate again.
        PanelSeparator { visible: root.refreshModes.length > 1; foreground: root.foreground }

        Column {
          width: parent.width
          spacing: Style.space(6)
          visible: root.refreshModes.length > 1

          PanelSectionHeader {
            text: "DISPLAY"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Row {
            id: refreshRow
            width: parent.width
            spacing: Style.space(6)

            readonly property int count: Math.max(1, root.refreshModes.length)
            readonly property real cellWidth: (width - spacing * (count - 1)) / count
            readonly property real cellHeight: Style.spacing.controlHeight + Style.space(6)

            Repeater {
              model: root.refreshModes

              Button {
                required property var modelData
                width: refreshRow.cellWidth
                height: refreshRow.cellHeight
                iconText: "󰍹"
                iconSize: Style.font.title
                text: root.hzLabel(modelData)
                tooltipText: "Set the screen to " + root.hzLabel(modelData)
                fontSize: Style.font.bodySmall
                foreground: root.foreground
                fontFamily: root.fontFamily
                horizontalPadding: Style.spacing.controlPaddingX
                verticalPadding: Style.spacing.controlPaddingY
                bordered: true
                active: root.refreshHz === modelData
                enabled: !root.refreshBusy
                onClicked: root.setRefresh(modelData)
              }
            }
          }
        }

        // ---------- Fan mode (EC thermal mode) ----------
        PanelSeparator { visible: root.showFanSection; foreground: root.foreground }

        Column {
          width: parent.width
          spacing: Style.space(6)
          visible: root.showFanSection

          PanelSectionHeader {
            text: "FAN"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Row {
            id: fanRow
            width: parent.width
            spacing: Style.space(6)

            readonly property real cellWidth: (width - spacing * (root.fanModes.length - 1)) / root.fanModes.length
            readonly property real cellHeight: Style.spacing.controlHeight + Style.space(6)

            Repeater {
              model: root.fanModes

              Button {
                required property var modelData
                width: fanRow.cellWidth
                height: fanRow.cellHeight
                iconText: modelData.icon
                iconSize: Style.font.title
                text: modelData.label
                tooltipText: modelData.tooltip
                fontSize: Style.font.bodySmall
                foreground: root.foreground
                fontFamily: root.fontFamily
                horizontalPadding: Style.spacing.controlPaddingX
                verticalPadding: Style.spacing.controlPaddingY
                bordered: true
                active: root.ecMode === modelData.mode
                enabled: root.hasFanControl && !root.fanBusy
                onClicked: root.setFanMode(modelData.mode)
              }
            }
          }

          Text {
            visible: root.loaded && !root.hasFanControl
            width: parent.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: "Fan control needs the minispace-fand service: sudo fan/minispace-fan-setup.sh install"
            color: root.foreground
            opacity: 0.6
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        // ---------- Device ----------
        PanelSeparator { foreground: root.foreground }

        Column {
          width: parent.width
          spacing: Style.space(6)

          PanelSectionHeader {
            text: "DEVICE"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          InfoPair { label: "Model"; value: root.loaded && root.snapshot.product_name ? String(root.snapshot.product_name) : "—" }
          InfoPair { label: "BIOS"; value: root.loaded && root.snapshot.bios_version ? String(root.snapshot.bios_version) : "—" }
          InfoPair { label: "Uptime"; value: root.loaded ? Model.formatUptime(root.snapshot.uptime_sec) : "—" }
        }

        // ---------- Actions ----------
        PanelSeparator { visible: root.hasBrightness; foreground: root.foreground }

        Row {
          id: actionRow
          visible: root.hasBrightness
          width: parent.width
          spacing: Style.space(6)

          readonly property real cellWidth: (width - spacing * (root.actions.length - 1)) / root.actions.length
          readonly property real cellHeight: Style.spacing.controlHeight + Style.space(6)

          Repeater {
            model: root.actions

            Button {
              required property var modelData
              required property int index
              width: actionRow.cellWidth
              height: actionRow.cellHeight
              iconText: modelData.icon
              iconSize: Style.font.title
              text: modelData.label
              tooltipText: modelData.tooltip
              fontSize: Style.font.bodySmall
              foreground: root.foreground
              fontFamily: root.fontFamily
              horizontalPadding: Style.spacing.controlPaddingX
              verticalPadding: Style.spacing.controlPaddingY
              bordered: true
              hasCursor: root.cursorActive && root.cursorIndex === index
              onClicked: modelData.run()
              onHovered: function(h) {
                if (h) {
                  root.cursorActive = true
                  root.cursorIndex = index
                }
              }
            }
          }
        }
      }
    }
  }

  // Label + detail on the left, percentage on the right, progress bar below.
  component Meter: Column {
    property string label: ""
    property string detail: ""
    property real level: -1

    width: parent.width
    spacing: Style.space(4)

    Row {
      width: parent.width
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: label
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
      }
      Text {
        textFormat: Text.PlainText
        text: detail
        color: root.foreground
        opacity: 0.55
        elide: Text.ElideRight
        width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth - parent.spacing * 2)
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        anchors.baseline: parent.children[0].baseline
      }
      Text {
        textFormat: Text.PlainText
        text: Model.formatPercent(level)
        color: level >= 90 ? Commons.Color.urgent : root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }

    Item {
      width: parent.width
      implicitHeight: Style.space(6)

      Rectangle {
        id: track
        anchors.fill: parent
        radius: height / 2
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)
      }

      Rectangle {
        anchors.left: track.left
        anchors.verticalCenter: track.verticalCenter
        height: track.height
        radius: track.radius
        color: level >= 90 ? Commons.Color.urgent : root.foreground
        width: level >= 0 ? Math.max(track.height, track.width * Math.min(1, level / 100)) : 0

        Behavior on width { NumberAnimation { duration: 320; easing.type: Easing.OutCubic } }
        Behavior on color { ColorAnimation { duration: 220 } }
      }
    }
  }

  component InfoPair: Row {
    property string label: ""
    property string value: ""

    width: parent.width
    spacing: Style.space(8)

    InfoLabel { text: label }
    Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth - parent.spacing * 2); height: 1 }
    InfoValue { text: value }
  }

  component InfoLabel: Text {
    textFormat: Text.PlainText
    color: root.foreground
    opacity: 0.6
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  component InfoValue: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
  }
}
