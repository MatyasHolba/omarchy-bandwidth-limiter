import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Bandwidth limiter: a speedometer in the bar showing the active limit, and a
// panel to cap download/upload speed for the whole computer or per app.
// All state lives in ~/.config/omarchy/bwlimit.json, managed by bin/bwlimit,
// which applies it through a small root helper (see install.sh).
Panel {
  id: root
  moduleName: "io.github.matyasholba.bandwidth-limiter"
  ipcTarget: "io.github.matyasholba.bandwidth-limiter"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string cli: decodeURIComponent(String(Qt.resolvedUrl("bin/bwlimit")).replace(/^file:\/\//, ""))
  // Slider stops in Mbit/s; the position after the last one means "unlimited".
  readonly property var presets: [0.5, 1, 2, 3, 5, 10, 15, 20, 30, 50, 75, 100, 150, 200, 300, 500, 750, 1000]

  property var status: ({ "interface": "", "global": { "down": 0, "up": 0 }, "apps": [], "limitedApps": 0, "helperInstalled": true, "error": "" })
  property real rxRate: 0
  property real txRate: 0
  property var lastSample: null
  property var pendingArgs: null
  property string expandedApp: ""
  // Profile editor: "" (closed), "new" or "rename" (of editTarget).
  property string editMode: ""
  property string editTarget: ""

  readonly property bool showLabel: setting("showLabel", true) !== false
  readonly property real globalDown: num(status.global ? status.global.down : 0)
  readonly property real globalUp: num(status.global ? status.global.up : 0)
  readonly property int limitedApps: Math.max(0, Math.round(num(status.limitedApps)))
  readonly property bool limitsOn: status.enabled !== false
  readonly property string activeProfile: String(status.activeProfile || "")
  readonly property var profiles: Array.isArray(status.profiles) ? status.profiles.filter(function(p) { return typeof p === "string" }).slice(0, 16) : []
  // The active profile has limits set (whether or not they're switched on).
  readonly property bool configured: globalDown > 0 || globalUp > 0 || limitedApps > 0
  readonly property bool limited: limitsOn && configured
  readonly property bool online: String(status["interface"] || "") !== ""
  readonly property bool busy: proc.running && proc.mutating

  readonly property string barLabel: {
    if (!limitsOn && configured) return strings.t("bar.paused")
    if (globalDown > 0) return fmtLimit(globalDown)
    if (globalUp > 0) return "↑ " + fmtLimit(globalUp)
    if (limitedApps > 0) return strings.t("bar.appsOnly")
    return strings.t("bar.unlimited")
  }

  readonly property string barTooltip: {
    var parts = []
    if (!limitsOn && configured) {
      parts.push(strings.t("bar.tooltip.paused").arg(activeProfile))
    } else {
      if (profiles.length > 1) parts.push(strings.t("bar.tooltip.profile").arg(activeProfile))
      if (globalDown > 0 || globalUp > 0)
        parts.push(strings.t("bar.tooltip.global").arg(fmtLimit(globalDown)).arg(fmtLimit(globalUp)))
      if (limitedApps > 0)
        parts.push(strings.tn("bar.tooltip.apps", limitedApps).arg(Commons.I18n.formatNumber(limitedApps)))
      if (!configured) parts.push(strings.t("bar.tooltip.unlimited"))
    }
    if (configured) parts.push(strings.t("bar.tooltip.hint"))
    return parts.join("\n")
  }

  readonly property string errorText: {
    var e = String(status.error || "")
    if (!status.helperInstalled || e === "helperMissing") return strings.t("error.helperMissing")
    if (e === "profileName") return strings.t("error.profileName")
    if (e !== "") return strings.t("error.apply").arg(e.substring(0, 200))
    return ""
  }

  // ---------- helpers ----------

  function num(v) {
    var n = Number(v)
    return isFinite(n) && n > 0 ? n : 0
  }

  function fmtLimit(mbit) {
    if (!(mbit > 0)) return strings.t("unlimited")
    if (mbit < 1) return Commons.I18n.formatNumber(Math.round(mbit * 1000)) + " kbit/s"
    return Commons.I18n.formatNumber(mbit, mbit % 1 ? 1 : 0) + " Mbit/s"
  }

  function fmtRate(bytesPerSec) {
    var mbit = bytesPerSec * 8 / 1e6
    if (mbit < 1) return Commons.I18n.formatNumber(Math.round(mbit * 1000)) + " kbit/s"
    return Commons.I18n.formatNumber(mbit, mbit < 10 ? 1 : 0) + " Mbit/s"
  }

  function indexFor(mbit) {
    if (!(mbit > 0)) return presets.length
    var best = 0
    for (var i = 1; i < presets.length; i++)
      if (Math.abs(presets[i] - mbit) < Math.abs(presets[best] - mbit)) best = i
    return best
  }

  function valueFor(index) {
    var i = Math.round(index)
    return i >= presets.length || i < 0 ? 0 : presets[i]
  }

  function appSummary(app) {
    var d = num(app.down), u = num(app.up)
    if (!d && !u) return strings.t("apps.summary.none")
    return strings.t("apps.summary").arg(d ? fmtLimit(d) : "∞").arg(u ? fmtLimit(u) : "∞")
  }

  // ---------- talking to bin/bwlimit ----------

  function run(args) {
    if (proc.running) {
      // A queued change wins over a queued refresh.
      if (args[0] === "status" && pendingArgs && pendingArgs[0] !== "status") return
      pendingArgs = args
      return
    }
    proc.mutating = args[0] !== "status"
    proc.command = [root.cli].concat(args)
    proc.running = true
  }

  function runPending() {
    if (!pendingArgs || proc.running) return
    var next = pendingArgs
    pendingArgs = null
    run(next)
  }

  function ingest(text) {
    var s
    try { s = JSON.parse(text) } catch (e) { return }
    if (!s || typeof s !== "object") return
    if (!Array.isArray(s.apps)) s.apps = []
    s.apps = s.apps.filter(function(a) { return a && typeof a.name === "string" && a.name.length <= 32 }).slice(0, 64)
    if (!s.global || typeof s.global !== "object") s.global = { "down": 0, "up": 0 }

    var now = Date.now()
    var rx = num(s.rxBytes), tx = num(s.txBytes)
    if (lastSample && lastSample.iface === s["interface"] && now - lastSample.t > 200) {
      var dt = (now - lastSample.t) / 1000
      rxRate = Math.max(0, (rx - lastSample.rx) / dt)
      txRate = Math.max(0, (tx - lastSample.tx) / dt)
    }
    lastSample = { "iface": s["interface"], "t": now, "rx": rx, "tx": tx }
    status = s
  }

  function setGlobal(down, up) {
    status = Object.assign({}, status, { "global": { "down": down, "up": up } })
    run(["set-global", String(down), String(up)])
  }

  function setApp(name, down, up) {
    var apps = status.apps.map(function(a) {
      return a.name === name ? Object.assign({}, a, { "down": down, "up": up }) : a
    })
    status = Object.assign({}, status, { "apps": apps })
    run(["set-app", name, String(down), String(up)])
  }

  function toggleEnabled() {
    status = Object.assign({}, status, { "enabled": !root.limitsOn })
    run(["enable", root.limitsOn ? "on" : "off"])
  }

  function useProfile(name) {
    if (name === activeProfile) return
    expandedApp = ""
    run(["profile-use", name])
  }

  function cleanName(text) {
    return String(text || "").replace(/\s+/g, " ").trim()
  }

  function nameAvailable(text) {
    var name = cleanName(text)
    if (name === "" || name.length > 24) return false
    if (editMode === "rename" && name === editTarget) return true
    return profiles.indexOf(name) < 0
  }

  function startEdit(mode, target) {
    editMode = mode
    editTarget = target || ""
  }

  function saveEdit(text) {
    if (!nameAvailable(text)) return
    var name = cleanName(text)
    if (editMode === "new") run(["profile-new", name])
    else if (editMode === "rename" && name !== editTarget) run(["profile-rename", editTarget, name])
    editMode = ""
  }

  function deleteEdited() {
    if (editMode === "rename" && profiles.length > 1) run(["profile-delete", editTarget])
    editMode = ""
  }

  function clearAll() {
    expandedApp = ""
    run(["clear"])
  }

  Process {
    id: proc
    property bool mutating: false
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.ingest(text) }
    onExited: Qt.callLater(root.runPending)
  }

  // Restore saved limits when the shell starts (they don't survive a reboot).
  Component.onCompleted: run(["apply"])

  // Pick up changes made elsewhere (e.g. `bwlimit enable toggle` in a terminal).
  FileView {
    path: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/omarchy/bwlimit.json"
    watchChanges: true
    printErrors: false
    onFileChanged: refreshDebounce.restart()
  }

  Timer { id: refreshDebounce; interval: 250; onTriggered: root.run(["status"]) }

  onOpenedChanged: {
    if (opened) {
      lastSample = null
      rxRate = 0
      txRate = 0
    } else {
      expandedApp = ""
      editMode = ""
    }
  }

  // Live numbers while the panel is open.
  Timer { interval: 2000; running: root.opened; repeat: true; triggeredOnStart: true; onTriggered: root.run(["status"]) }

  // Keep limits attached to apps that restart and follow network changes.
  Timer { interval: 15000; running: root.limited && !root.opened; repeat: true; onTriggered: root.run(["apply"]) }
  Timer { interval: 10000; running: root.limited && root.opened; repeat: true; onTriggered: root.run(["apply"]) }

  // ---------- bar ----------

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  TextMetrics {
    id: labelMetrics
    font.family: root.bar ? root.bar.fontFamily : Style.font.family
    font.pixelSize: Style.bar.iconFont
    text: button.labelText
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.limited ? "\u{f0f86}" : "\u{f04c5}"
    active: root.limited
    dimmed: !root.limitsOn && root.configured
    labelText: root.showLabel && !vertical ? root.barLabel : ""
    slotSize: Style.bar.iconSlot + (labelText !== "" ? labelMetrics.advanceWidth + Style.space(6) : 0)
    tooltipText: root.opened ? "" : root.barTooltip
    // Left: panel · Right: limits on/off in one click.
    onPressed: function(b) {
      if (b === Qt.RightButton) root.toggleEnabled()
      else root.toggle()
    }
  }

  // ---------- panel ----------

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // Hero: icon · title / state · current throughput
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight)

          ToggleSwitch {
            id: powerSwitch
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            checked: root.limitsOn
            foreground: root.bar.foreground
            accent: Commons.Color.urgent
            onToggled: root.toggleEnabled()
          }

          PlainText {
            id: heroIcon
            text: root.limited ? "\u{f0f86}" : "\u{f04c5}"
            color: root.limited ? Commons.Color.urgent : root.bar.foreground
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            Behavior on color { ColorAnimation { duration: Style.duration(200) } }
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: powerSwitch.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            PlainText {
              width: parent.width
              text: strings.t("title")
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
            }

            PlainText {
              width: parent.width
              text: root.busy ? strings.t("pending").toUpperCase()
                : !root.online ? strings.t("hero.offline").toUpperCase()
                : !root.limitsOn && root.configured ? strings.t("hero.paused")
                : root.limited ? strings.t("hero.limited") : strings.t("hero.unlimited")
              color: root.limited && root.online ? Commons.Color.urgent : Qt.darker(root.bar.foreground, 1.4)
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
            }

            PlainText {
              width: parent.width
              visible: root.online
              text: String(root.status["interface"]) + " · " + strings.t("now").arg(root.fmtRate(root.rxRate)).arg(root.fmtRate(root.txRate))
              opacity: 0.6
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
            }
          }
        }

        PlainText {
          width: parent.width
          visible: root.errorText !== ""
          text: root.errorText
          color: Commons.Color.urgent
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.WordWrap
        }

        PanelSeparator { foreground: root.bar.foreground }

        // Profiles: one click switches between saved sets of limits.
        Column {
          width: parent.width
          spacing: Style.space(8)

          PanelSectionHeader {
            text: strings.t("section.profile")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          Flow {
            width: parent.width
            spacing: Style.space(6)

            Repeater {
              model: root.profiles

              Button {
                required property var modelData
                text: String(modelData)
                active: modelData === root.activeProfile
                bordered: true
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: root.useProfile(String(modelData))
                onRightClicked: root.startEdit("rename", String(modelData))
              }
            }

            Button {
              visible: root.profiles.length < 16
              iconText: "\u{f0415}"
              text: root.profiles.length <= 1 ? strings.t("profile.new") : ""
              tooltipText: strings.t("profile.new")
              bordered: true
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: root.startEdit("new", "")
            }
          }

          // Inline editor for a new or renamed profile.
          Column {
            visible: root.editMode !== ""
            width: parent.width
            spacing: Style.space(6)

            onVisibleChanged: if (visible) {
              nameField.text = root.editMode === "rename" ? root.editTarget : ""
              Qt.callLater(function() { nameField.forceActiveFocus(); nameField.selectAll() })
            }

            TextField {
              id: nameField
              width: parent.width
              placeholderText: strings.t("profile.placeholder")
              foreground: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
              maximumLength: 24
              Keys.onReturnPressed: root.saveEdit(text)
              Keys.onEnterPressed: root.saveEdit(text)
              Keys.onEscapePressed: root.editMode = ""
            }

            PlainText {
              width: parent.width
              visible: nameField.text !== "" && !root.nameAvailable(nameField.text)
              text: strings.t("profile.invalid")
              color: Commons.Color.urgent
              font.pixelSize: Style.font.caption
            }

            Row {
              spacing: Style.space(6)

              Button {
                text: strings.t("profile.save")
                iconText: "\u{f012c}"
                bordered: true
                enabled: root.nameAvailable(nameField.text)
                opacity: enabled ? 1 : 0.5
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: root.saveEdit(nameField.text)
              }

              Button {
                visible: root.editMode === "rename" && root.profiles.length > 1
                text: strings.t("profile.delete")
                iconText: "\u{f01b4}"
                bordered: true
                foreground: Commons.Color.urgent
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: root.deleteEdited()
              }

              Button {
                text: strings.t("profile.cancel")
                bordered: true
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: root.editMode = ""
              }
            }
          }

          PlainText {
            width: parent.width
            visible: root.profiles.length > 1 && root.editMode === ""
            text: strings.t("profile.hint")
            opacity: 0.5
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }
        }

        PanelSeparator { foreground: root.bar.foreground }

        // Whole computer
        Column {
          width: parent.width
          spacing: Style.space(10)
          opacity: root.limitsOn ? 1 : 0.55

          PanelSectionHeader {
            text: strings.t("section.global")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          LimitRow {
            label: strings.t("download")
            glyph: "\u{f01da}"
            mbit: root.globalDown
            onChosen: function(v) { root.setGlobal(v, root.globalUp) }
          }

          LimitRow {
            label: strings.t("upload")
            glyph: "\u{f0552}"
            mbit: root.globalUp
            onChosen: function(v) { root.setGlobal(root.globalDown, v) }
          }
        }

        PanelSeparator { foreground: root.bar.foreground }

        // Per app
        Column {
          width: parent.width
          spacing: Style.space(6)
          opacity: root.limitsOn ? 1 : 0.55

          PanelSectionHeader {
            text: strings.t("section.apps")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          PlainText {
            width: parent.width
            visible: root.status.apps.length === 0
            text: strings.t("apps.empty")
            opacity: 0.6
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          Flickable {
            id: appsFlick
            width: parent.width
            height: Math.min(appsColumn.implicitHeight, Style.space(300))
            contentHeight: appsColumn.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height

            Column {
              id: appsColumn
              width: appsFlick.width
              spacing: Style.space(4)

              Repeater {
                model: root.status.apps

                Column {
                  id: appItem
                  required property var modelData
                  readonly property string name: String(modelData.name)
                  readonly property bool expanded: root.expandedApp === name
                  readonly property bool appLimited: root.num(modelData.down) > 0 || root.num(modelData.up) > 0
                  width: appsColumn.width
                  spacing: Style.space(8)

                  Button {
                    width: parent.width
                    leftAlign: true
                    bordered: appItem.expanded
                    active: appItem.expanded
                    foreground: appItem.appLimited ? Commons.Color.urgent : root.bar.foreground
                    fontFamily: root.bar.fontFamily
                    fontSize: Style.font.bodySmall
                    iconText: appItem.expanded ? "\u{f0140}" : "\u{f0142}"
                    iconSize: Style.font.bodySmall
                    text: appItem.name
                      + (appItem.modelData.running ? "" : " (" + strings.t("apps.notRunning") + ")")
                      + "  ·  " + root.appSummary(appItem.modelData)
                    onClicked: root.expandedApp = appItem.expanded ? "" : appItem.name
                  }

                  Column {
                    visible: appItem.expanded
                    width: parent.width - Style.space(12)
                    x: Style.space(12)
                    spacing: Style.space(8)
                    bottomPadding: Style.space(6)

                    LimitRow {
                      label: strings.t("download")
                      glyph: "\u{f01da}"
                      mbit: root.num(appItem.modelData.down)
                      onChosen: function(v) { root.setApp(appItem.name, v, root.num(appItem.modelData.up)) }
                    }

                    LimitRow {
                      label: strings.t("upload")
                      glyph: "\u{f0552}"
                      mbit: root.num(appItem.modelData.up)
                      onChosen: function(v) { root.setApp(appItem.name, root.num(appItem.modelData.down), v) }
                    }
                  }
                }
              }
            }
          }
        }

        Button {
          visible: root.configured
          width: parent.width
          bordered: true
          iconText: "\u{f0156}"
          text: strings.t("clearAll")
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          fontSize: Style.font.bodySmall
          onClicked: root.clearAll()
        }
      }
    }
  }

  // One direction's limit: label + value, and a slider over the preset stops
  // where the far right end means "unlimited". Applies when released.
  component LimitRow: Column {
    id: limitRow
    property string label: ""
    property string glyph: ""
    property real mbit: 0
    property real previewIndex: -1
    signal chosen(real mbit)

    readonly property real shownMbit: previewIndex >= 0 ? root.valueFor(previewIndex) : mbit

    width: parent ? parent.width : 0
    spacing: Style.space(4)

    Item {
      width: parent.width
      implicitHeight: rowLabel.implicitHeight

      PlainText {
        id: rowLabel
        anchors.left: parent.left
        text: limitRow.glyph + "  " + limitRow.label
        opacity: 0.7
        font.pixelSize: Style.font.bodySmall
      }

      PlainText {
        anchors.right: parent.right
        text: root.fmtLimit(limitRow.shownMbit)
        color: limitRow.shownMbit > 0 ? Commons.Color.urgent : root.bar.foreground
        font.pixelSize: Style.font.bodySmall
        font.bold: true
      }
    }

    PanelSlider {
      width: parent.width
      bar: root.bar
      minimum: 0
      maximum: root.presets.length
      step: 1
      integer: true
      value: root.indexFor(limitRow.mbit)
      fillColor: limitRow.shownMbit > 0 ? Commons.Color.urgent : (root.bar ? root.bar.foreground : Commons.Color.foreground)
      onMoved: function(v) { limitRow.previewIndex = v }
      onReleased: function(v) {
        limitRow.previewIndex = -1
        var next = root.valueFor(v)
        if (next !== limitRow.mbit) limitRow.chosen(next)
      }
    }
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.bar ? root.bar.foreground : Commons.Color.foreground
    font.family: root.bar ? root.bar.fontFamily : Style.font.family
  }
}
