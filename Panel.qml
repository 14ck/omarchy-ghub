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
  moduleName: "io.github.simplj.g502"
  ipcTarget: "g502"
  // Own the IpcHandler so `tab` can sit next to the standard methods.
  manageIpc: false

  readonly property string gctl: decodeURIComponent(String(Qt.resolvedUrl("bin/gctl")).replace(/^file:\/\//, ""))
  readonly property bool showBattery: setting("showBattery", true) === true
  readonly property bool hideWhenDisconnected: setting("hideWhenDisconnected", false) === true

  property var battery: null
  property var status: null
  property string error: ""
  property string tab: "dpi"
  // Button index whose free-form key/combo entry is open, or -1.
  property int customButton: -1
  // gctl commands waiting their turn; each one commits to the mouse, so they
  // run strictly one after another.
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
    actionProc.command = [root.gctl].concat(queue[0])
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
    status = result.data
    battery = result.data.battery
    error = ""
  }

  function refresh() {
    if (!statusProc.running) statusProc.running = true
  }

  onOpenedChanged: {
    if (opened) refresh()
    else customButton = -1
  }

  IpcHandler {
    target: "g502"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    // omarchy-shell g502 tab buttons
    function tab(name: string): void {
      if (["dpi", "buttons", "profiles"].indexOf(name) === -1) return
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
        if (result.ok) root.battery = result.data.battery
      }
    }
  }

  Process {
    id: statusProc
    command: [root.gctl, "status"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applyStatus(text) }
  }

  Process {
    id: actionProc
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
    text: Model.barText(root.battery, root.showBattery && !vertical)
    slotSize: Style.bar.iconSlot * (root.showBattery && root.present && !vertical ? 2.2 : 1)
    opacity: root.present ? 1 : 0.45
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
    contentWidth: panel.fittedContentWidth(Style.space(360))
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
              text: root.status ? root.status.device.name : "G502 X"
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
          visible: root.profile !== null
          value: root.tab
          options: [{ value: "dpi", label: "DPI" }, { value: "buttons", label: "Buttons" }, { value: "profiles", label: "Profiles" }]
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
