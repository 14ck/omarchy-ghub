import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Bar icon with the mouse battery; the popup edits the active onboard profile
// through bin/gctl. Every write prints the fresh status, so the panel never
// guesses what the mouse ended up with.
Panel {
  id: root
  moduleName: "io.github.simplj.ghub"
  ipcTarget: "ghub"
  // Own the IpcHandler so `tab` can sit next to the standard methods.
  manageIpc: false

  readonly property string gctl: decodeURIComponent(String(Qt.resolvedUrl("bin/gctl")).replace(/^file:\/\//, ""))
  readonly property bool showBattery: setting("showBattery", true) === true
  readonly property bool hideWhenDisconnected: setting("hideWhenDisconnected", false) === true
  readonly property int lowBatteryThreshold: Number(setting("lowBatteryThreshold", 15))
  readonly property bool batteryLow: Model.isLow(battery, lowBatteryThreshold)
  // Set once the low-battery notification went out for this discharge.
  property bool notifiedLowBattery: false

  property var battery: null
  // Whether the first battery read is in, so the login read doesn't count as connecting.
  property bool batteryRead: false
  property var status: null
  // Software layer (macros, G-Shift, app rules) from ~/.config/omarchy/ghub.
  property var softLayer: null
  // `hyprctl clients -j`, for the Apps tab's add list.
  property string clients: "[]"
  property string error: ""
  property string tab: "dpi"
  // Button index whose free-form key/combo entry is open, or -1.
  property int customButton: -1
  // The same for the G-Shift tab: a button index, "wheel-up"/"wheel-down", or null.
  property var customShift: null
  // gctl commands waiting their turn; each one commits to the mouse, so they
  // run strictly one after another. An entry is an argv list, or
  // { args, input } when part of it goes over stdin (see Model.withStdin).
  property var queue: []

  readonly property bool present: battery !== null
  readonly property var profile: Model.activeProfile(status)
  readonly property bool busy: actionProc.running || queue.length > 0

  visible: present || !hideWhenDisconnected
  implicitWidth: visible ? button.implicitWidth : 0
  implicitHeight: visible ? button.implicitHeight : 0

  function runAll(commands) {
    if (commands.length === 0) return
    queue = queue.concat(commands)
    pump()
  }

  function run(args) { runAll([args]) }

  function pump() {
    if (actionProc.running || queue.length === 0) return
    var next = queue[0]
    var piped = next.args !== undefined
    actionProc.input = piped ? next.input : ""
    actionProc.stdinEnabled = piped
    actionProc.command = [root.gctl].concat(piped ? next.args : next)
    queue = queue.slice(1)
    actionProc.running = true
  }

  function applyStatus(text) {
    var result = Model.parseResult(text)
    if (!result.ok) {
      error = result.error
      // A failed step makes the rest of a multi-step change meaningless.
      queue = []
      // Dropdowns already show what was picked; re-read so they snap back.
      refresh()
      return
    }
    // Layer commands answer with the layer only; device commands with everything.
    var data = result.data
    if (data.profiles) status = data
    if (data.layer) softLayer = data.layer
    if (data.battery !== undefined) battery = data.battery
    error = ""
  }

  // One bar per monitor means one widget per monitor; only the first one
  // sends the notification, the way omapods owns its connection card.
  function ownsNotifications() {
    if (!root.bar || typeof root.bar.moduleWidgets !== "function") return true
    var widgets = root.bar.moduleWidgets(root.moduleName)
    return widgets.length === 0 || widgets[0] === root
  }

  function checkLowBattery() {
    var state = Model.lowBatteryCheck(battery, lowBatteryThreshold, notifiedLowBattery)
    notifiedLowBattery = state.notified
    if (!state.notify || !ownsNotifications() || warningProc.running) return
    warningProc.command = ["omarchy-notification-send", "-g", Model.MOUSE_ICON, "-u", "critical",
                           "-i", "battery-caution", "-t", "30000",
                           "Charge your mouse", Model.lowBatteryMessage(battery)]
    warningProc.running = true
  }

  onBatteryChanged: checkLowBattery()
  onLowBatteryThresholdChanged: checkLowBattery()

  function refresh() {
    if (!statusProc.running) statusProc.running = true
    if (!clientsProc.running) clientsProc.running = true
  }

  onOpenedChanged: {
    if (opened) refresh()
    else {
      customButton = -1
      customShift = null
    }
  }

  IpcHandler {
    target: "ghub"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    // omarchy-shell ghub tab macros
    function tab(name: string): void {
      if (["dpi", "buttons", "gshift", "macros", "apps", "profiles"].indexOf(name) === -1) return
      root.tab = name
      root.open()
    }
  }

  Process {
    id: batteryProc
    command: [root.gctl, "battery"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var result = Model.parseResult(text)
        if (!result.ok) return
        var connected = result.data.battery !== null && root.batteryRead && root.battery === null
        root.battery = result.data.battery
        root.batteryRead = true
        // The mouse came online: put it on the default profile once it's settled.
        if (connected && root.ownsNotifications()) resyncTimer.restart()
      }
    }
  }

  Process {
    id: statusProc
    command: [root.gctl, "status"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applyStatus(text) }
  }

  Process {
    id: warningProc
  }

  // The hidpp battery sends a uevent when the mouse connects or drops, so
  // the bar doesn't wait for the minute poll to notice.
  Process {
    id: udevProc
    running: true
    command: ["udevadm", "monitor", "--udev", "--subsystem-match=power_supply"]
    stdout: SplitParser {
      onRead: function(line) { if (line.indexOf("hidpp_battery") !== -1) batteryDebounce.restart() }
    }
    onExited: udevRestart.restart()
  }

  Timer {
    id: udevRestart
    interval: 5000
    onTriggered: udevProc.running = true
  }

  Timer {
    id: batteryDebounce
    interval: 500
    onTriggered: if (!batteryProc.running) batteryProc.running = true
  }

  // ratbagd and the mouse need a moment after connecting before writes stick.
  Timer {
    id: resyncTimer
    interval: 3000
    onTriggered: root.run(["profile", "resync"])
  }

  Process {
    id: clientsProc
    command: ["hyprctl", "clients", "-j"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.clients = text }
  }

  Process {
    id: actionProc
    // Macro steps can hold private text, so they go over stdin, not argv
    // where any local process can read them. Closing stdin ends the input.
    property string input: ""
    onStarted: {
      if (stdinEnabled) {
        write(input)
        input = ""
        stdinEnabled = false
      }
    }
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applyStatus(text) }
    onExited: root.pump()
  }

  // The kernel updates the hidpp battery about once a minute; reading sysfs
  // is all `gctl battery` does, so this never wakes ratbagd.
  Timer {
    interval: 60000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: if (!batteryProc.running) batteryProc.running = true
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: Model.MOUSE_ICON
    labelText: Model.barLabel(root.battery, root.showBattery && !vertical)
    opacity: root.present ? 1 : 0.45
    active: root.batteryLow
    tooltipText: Model.tooltip(root.battery)
    onPressed: function(b) { root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    // Wide enough for the tab row, which doesn't wrap. contentWidth is the
    // whole card, so the padding and border go on top.
    contentWidth: panel.fittedContentWidth(Math.max(Style.space(360), tabs.implicitWidth
      + panel.padding * 2 + Border.left(panel.borderSpec) + Border.right(panel.borderSpec)))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        // ---------- Header: icon · name/summary · battery ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: Model.MOUSE_ICON
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(12)
            anchors.right: heroBattery.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              textFormat: Text.PlainText
              text: root.status ? root.status.device.name : "Logitech Mouse"
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }

            Text {
              textFormat: Text.PlainText
              text: root.busy ? "WRITING TO MOUSE…" : Model.summary(root.status).toUpperCase()
              color: Qt.darker(root.bar.foreground, 1.4)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }

          Text {
            id: heroBattery
            textFormat: Text.PlainText
            text: Model.batteryLabel(root.battery) || "—"
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.displayLarge
            font.bold: true
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        Text {
          visible: root.error !== ""
          width: parent.width
          wrapMode: Text.Wrap
          textFormat: Text.PlainText
          text: root.error
          color: Commons.Color.accent
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        Text {
          visible: root.status === null && root.error === ""
          textFormat: Text.PlainText
          text: "Reading the mouse…"
          color: root.bar.foreground
          opacity: 0.6
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        ButtonGroup {
          id: tabs
          visible: root.profile !== null
          value: root.tab
          options: [
            { value: "dpi", label: "DPI" }, { value: "buttons", label: "Buttons" },
            { value: "gshift", label: "G-Shift" }, { value: "macros", label: "Macros" },
            { value: "apps", label: "Apps" }, { value: "profiles", label: "Profiles" }
          ]
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          fontSize: Style.font.bodySmall
          onChanged: function(v) { root.tab = v }
        }

        PanelSeparator {
          visible: root.profile !== null
          foreground: root.bar.foreground
        }

        // ---------- DPI: the active profile's stages ----------
        Column {
          visible: root.profile !== null && root.tab === "dpi"
          width: parent.width
          spacing: Style.space(8)

          PanelSectionHeader {
            text: "DPI STAGES · " + Model.profileLabel(root.profile).toUpperCase()
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          Repeater {
            model: Model.stageRows(root.profile)

            Row {
              id: stageRow
              required property var modelData
              width: parent.width
              spacing: Style.space(6)

              Button {
                id: stageButton
                width: Style.space(96)
                text: stageRow.modelData.label
                fontSize: Style.font.bodySmall
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                bordered: true
                active: stageRow.modelData.active
                tooltipText: stageRow.modelData.active ? "Active stage" : "Switch to this stage"
                onClicked: if (!stageRow.modelData.active) root.run(["dpi", "use", String(stageRow.modelData.index)])
              }

              Dropdown {
                width: stageRow.width - stageButton.width - defaultButton.width - stageRow.spacing * 2
                showLabel: false
                value: String(stageRow.modelData.dpi)
                options: Model.dpiOptions(root.profile, stageRow.modelData.dpi)
                fontFamily: root.bar.fontFamily
                onChanged: function(v) {
                  if (v !== String(stageRow.modelData.dpi))
                    root.run(["dpi", "set", String(stageRow.modelData.index), v])
                }
              }

              Button {
                id: defaultButton
                width: Style.space(34)
                iconText: stageRow.modelData.isDefault ? "" : ""  // filled / outline star
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                bordered: true
                tooltipText: stageRow.modelData.isDefault
                  ? "Default stage: used when the profile loads"
                  : "Make this the default stage"
                onClicked: if (!stageRow.modelData.isDefault) root.run(["dpi", "default", String(stageRow.modelData.index)])
              }
            }
          }
        }

        // ---------- Buttons: the active profile's mapping ----------
        Column {
          visible: root.profile !== null && root.tab === "buttons"
          width: parent.width
          spacing: Style.space(6)

          PanelSectionHeader {
            text: "BUTTONS · " + Model.profileLabel(root.profile).toUpperCase()
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          Repeater {
            model: Model.buttonRows(root.profile)

            Column {
              id: buttonRow
              required property var modelData
              width: parent.width
              spacing: Style.space(4)

              Row {
                width: parent.width
                spacing: Style.space(6)

                Text {
                  id: buttonLabel
                  width: Style.space(118)
                  height: actionDropdown.height
                  verticalAlignment: Text.AlignVCenter
                  textFormat: Text.PlainText
                  text: buttonRow.modelData.name
                  color: root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideRight
                }

                Dropdown {
                  id: actionDropdown
                  visible: !buttonRow.modelData.locked
                  width: parent.width - buttonLabel.width - parent.spacing
                  showLabel: false
                  value: root.customButton === buttonRow.modelData.index ? Model.CUSTOM : buttonRow.modelData.spec
                  options: buttonRow.modelData.options
                  fontFamily: root.bar.fontFamily
                  onChanged: function(v) {
                    if (v === Model.CUSTOM) {
                      root.customButton = buttonRow.modelData.index
                      return
                    }
                    root.customButton = -1
                    if (v !== Model.CURRENT && v !== buttonRow.modelData.spec)
                      root.run(["button", "set", String(buttonRow.modelData.index), v])
                  }
                }

                Text {
                  visible: buttonRow.modelData.locked
                  height: buttonLabel.height
                  verticalAlignment: Text.AlignVCenter
                  textFormat: Text.PlainText
                  text: buttonRow.modelData.label + " (locked)"
                  color: root.bar.foreground
                  opacity: 0.6
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }

              TextField {
                visible: root.customButton === buttonRow.modelData.index
                x: buttonLabel.width + Style.space(6)
                width: parent.width - x
                placeholderText: "Key or combo, e.g. volumeup or ctrl+shift+t"
                foreground: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                onVisibleChanged: if (visible) { text = ""; forceActiveFocus() }
                onAccepted: {
                  var spec = Model.customSpec(text)
                  root.customButton = -1
                  if (spec) root.run(["button", "set", String(buttonRow.modelData.index), spec])
                  keyCatcher.forceActiveFocus()
                }
              }
            }
          }

          Text {
            visible: Model.buttonRows(root.profile).some(function(r) { return r.unreadable })
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: "G Hub macros that libratbag can't read still work on the mouse. Pick a new action to replace one."
            color: root.bar.foreground
            opacity: 0.6
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        // ---------- G-Shift: the buttons again, with G-Shift held ----------
        Column {
          visible: root.profile !== null && root.tab === "gshift"
          width: parent.width
          spacing: Style.space(6)

          PanelSectionHeader {
            text: "G-SHIFT KEY (HOLD FOR THE SECOND LAYER)"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          Dropdown {
            width: parent.width
            showLabel: false
            value: root.softLayer && root.softLayer.gshift ? root.softLayer.gshift : "none"
            options: Model.gshiftOptions(root.profile, root.softLayer)
            fontFamily: root.bar.fontFamily
            onChanged: function(v) { root.run(["gshift", "set", v]) }
          }

          Text {
            visible: !(root.softLayer && root.softLayer.gshift)
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: "Set the button you want to hold to one of F13–F19, F23 or F24 on the Buttons tab, then pick that key here."
            color: root.bar.foreground
            opacity: 0.6
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
          }

          PanelSectionHeader {
            visible: !!(root.softLayer && root.softLayer.gshift)
            text: "WITH G-SHIFT HELD · " + Model.profileLabel(root.profile).toUpperCase()
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          Repeater {
            model: Model.shiftRows(root.profile, root.softLayer)

            Column {
              id: shiftRow
              required property var modelData
              width: parent.width
              spacing: Style.space(4)

              Row {
                width: parent.width
                spacing: Style.space(6)

                Text {
                  id: shiftLabel
                  width: Style.space(118)
                  height: shiftDropdown.height
                  verticalAlignment: Text.AlignVCenter
                  textFormat: Text.PlainText
                  text: shiftRow.modelData.name
                  color: root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideRight
                }

                Dropdown {
                  id: shiftDropdown
                  visible: shiftRow.modelData.note === ""
                  width: parent.width - shiftLabel.width - parent.spacing
                  showLabel: false
                  value: root.customShift === shiftRow.modelData.index ? Model.CUSTOM : shiftRow.modelData.spec
                  options: shiftRow.modelData.options
                  fontFamily: root.bar.fontFamily
                  onChanged: function(v) {
                    if (v === Model.CUSTOM) {
                      root.customShift = shiftRow.modelData.index
                      return
                    }
                    root.customShift = null
                    if (v !== shiftRow.modelData.spec)
                      root.runAll(Model.shiftCommands(root.profile, shiftRow.modelData, v))
                  }
                }

                Text {
                  visible: shiftRow.modelData.note !== ""
                  width: parent.width - shiftLabel.width - parent.spacing
                  height: shiftLabel.height
                  verticalAlignment: Text.AlignVCenter
                  textFormat: Text.PlainText
                  text: shiftRow.modelData.note
                  color: root.bar.foreground
                  opacity: 0.6
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideRight
                }
              }

              TextField {
                visible: root.customShift === shiftRow.modelData.index
                x: shiftLabel.width + Style.space(6)
                width: parent.width - x
                placeholderText: "Steps, e.g. ctrl+c or text:\"hi\""
                foreground: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                onVisibleChanged: if (visible) { text = ""; forceActiveFocus() }
                onAccepted: {
                  var steps = text.trim()
                  root.customShift = null
                  if (steps) root.runAll(Model.shiftCommands(root.profile, shiftRow.modelData, steps))
                  keyCatcher.forceActiveFocus()
                }
              }
            }
          }

          Text {
            visible: !!(root.softLayer && root.softLayer.gshift)
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: "Buttons left on Same as normal work as usual while G-Shift is held. DPI and profile buttons act on the mouse itself, so G-Shift can't catch them; move them to a mouse button or key first."
            color: root.bar.foreground
            opacity: 0.6
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        // ---------- Macros: what the software keys do ----------
        Column {
          visible: root.profile !== null && root.tab === "macros"
          width: parent.width
          spacing: Style.space(8)

          PanelSectionHeader {
            text: "SOFTWARE MACROS"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          Repeater {
            model: Model.softKeyRows(root.profile, root.softLayer)

            Column {
              id: macroRow
              required property var modelData
              width: parent.width
              spacing: Style.space(4)

              Text {
                textFormat: Text.PlainText
                text: macroRow.modelData.caption
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
                elide: Text.ElideRight
                width: parent.width
              }

              TextField {
                width: parent.width
                text: macroRow.modelData.normal
                placeholderText: "Steps, e.g. ctrl+c (Enter to save, empty clears)"
                foreground: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                onAccepted: {
                  if (text !== macroRow.modelData.normal)
                    root.run(text.trim() ? Model.withStdin(["macro", "set", macroRow.modelData.key], text.trim())
                                         : ["macro", "clear", macroRow.modelData.key])
                  keyCatcher.forceActiveFocus()
                }
              }

            }
          }

          Text {
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: Model.softKeyRows(root.profile, root.softLayer).length === 0
              ? "Set a button to one of F13–F19, F23 or F24 on the Buttons tab, then give that key a macro here."
              : "Steps: ctrl+c · return · text:\"hello\" · 250ms · exec:\"notify-send hi\""
            color: root.bar.foreground
            opacity: 0.6
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        // ---------- Apps: per-app onboard profile ----------
        Column {
          visible: root.profile !== null && root.tab === "apps"
          width: parent.width
          spacing: Style.space(8)

          PanelSectionHeader {
            text: "PROFILE WHEN NO RULE MATCHES"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          ButtonGroup {
            value: root.softLayer && root.softLayer.fallback_profile !== null && root.softLayer.fallback_profile !== undefined
              ? String(root.softLayer.fallback_profile) : "none"
            options: Model.fallbackOptions(root.status)
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.bodySmall
            onChanged: function(v) { root.run(["app", "fallback", v]) }
          }

          PanelSectionHeader {
            text: "APP RULES"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          Repeater {
            model: Model.appRows(root.softLayer)

            Row {
              id: appRow
              required property var modelData
              width: parent.width
              spacing: Style.space(6)

              Text {
                width: parent.width - appProfile.width - removeApp.width - parent.spacing * 2
                height: appProfile.height
                verticalAlignment: Text.AlignVCenter
                textFormat: Text.PlainText
                text: appRow.modelData.cls
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
              }

              Dropdown {
                id: appProfile
                width: Style.space(110)
                showLabel: false
                value: appRow.modelData.profile
                options: Model.enabledProfileOptions(root.status).map(function(o) {
                  return { value: o.value, label: "Profile " + o.label }
                })
                fontFamily: root.bar.fontFamily
                onChanged: function(v) { if (v !== appRow.modelData.profile) root.run(["app", "set", appRow.modelData.cls, v]) }
              }

              Button {
                id: removeApp
                width: Style.space(34)
                iconText: ""  // nf-fa-times
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                bordered: true
                tooltipText: "Remove this rule"
                onClicked: root.run(["app", "clear", appRow.modelData.cls])
              }
            }
          }

          Dropdown {
            width: parent.width
            showLabel: false
            value: Model.ADD_APP
            options: Model.clientOptions(root.clients, root.softLayer)
            fontFamily: root.bar.fontFamily
            onChanged: function(v) {
              if (v !== Model.ADD_APP && root.profile)
                root.run(["app", "set", v, String(root.profile.index)])
            }
          }

          Text {
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: "Focusing a ruled app switches the mouse to its onboard profile. New rules start on the active profile."
            color: root.bar.foreground
            opacity: 0.6
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        // ---------- Profiles: slot, report rate, name ----------
        Column {
          visible: root.profile !== null && root.tab === "profiles"
          width: parent.width
          spacing: Style.space(10)

          PanelSectionHeader {
            text: "ONBOARD PROFILE"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          ButtonGroup {
            value: root.profile ? String(root.profile.index) : ""
            options: Model.profileOptions(root.status)
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.bodySmall
            onChanged: function(v) { root.runAll(Model.useProfileCommands(root.status, Number(v))) }
          }

          PanelSectionHeader {
            text: "DEFAULT PROFILE"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          Dropdown {
            width: parent.width
            showLabel: false
            value: Model.defaultProfileValue(root.softLayer)
            options: Model.defaultProfileOptions(root.status)
            fontFamily: root.bar.fontFamily
            onChanged: function(v) {
              if (v !== Model.defaultProfileValue(root.softLayer)) root.run(["profile", "default", v])
            }
          }

          Text {
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: "Applied at login and whenever the mouse connects."
            color: root.bar.foreground
            opacity: 0.6
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          PanelSectionHeader {
            text: "REPORT RATE (HZ)"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          ButtonGroup {
            value: root.profile ? String(root.profile.report_rate) : ""
            options: Model.rateOptions(root.profile)
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.bodySmall
            onChanged: function(v) { if (root.profile && v !== String(root.profile.report_rate)) root.run(["rate", "set", v]) }
          }

          PanelSectionHeader {
            text: "NAME"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          TextField {
            id: nameField
            width: parent.width
            text: root.profile ? root.profile.name : ""
            placeholderText: root.profile ? "Profile " + (root.profile.index + 1) + " (Enter to save)" : ""
            foreground: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
            onAccepted: {
              if (root.profile && text !== root.profile.name)
                root.run(["profile", "rename", String(root.profile.index), text])
              keyCatcher.forceActiveFocus()
            }
          }
        }
      }
    }
  }
}
