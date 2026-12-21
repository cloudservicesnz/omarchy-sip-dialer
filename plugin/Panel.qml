import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as ShellTheme
import qs.Ui

Panel {
  id: root
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  readonly property string dialerBin: Quickshell.env("HOME") + "/.local/bin/omarchy-dialer"

  property bool registered: false
  property string callState: "offline"
  property string activeCall: ""
  property string extension: ""
  property string server: ""
  property string dialNumber: ""
  property int callSeconds: 0
  property bool connectedAudioCall: false
  property bool ringing: false
  readonly property string callLabel: connectedAudioCall ? "Connected" : (ringing ? "Ringing" : "Connecting")
  property var recentList: []

  // Drawer states
  property bool showAudioSettings: false
  property bool showCodecSettings: false
  property bool showLogs: false
  property string logOutput: "Loading logs..."
  property string lastMessage: ""
  property bool isError: false

  // Audio settings state
  property var audioInputs: []
  property var audioOutputs: []
  property string ringMode: "both"
  property int ringVolume: 65
  property var ringTones: []
  property string ringTone: ""
  property string ringToneToSave: ""
  property string ringMessage: ""
  property int ringRevision: 0
  property bool ringSavePending: false
  function ringCommand(action, tone) {
    var command = [dialerBin, action, ringMode, String(ringVolume)]
    if (tone) command.push("--tone", tone)
    return command
  }
  function saveRing() {
    ringMessage = ""
    ringRevision++
    ringSavePending = true
    saveRingTimer.restart()
  }
  function flushRing() {
    if (!ringSavePending || ringSaveProcess.running) return
    ringSavePending = false
    ringSaveProcess.tone = ringToneToSave
    ringSaveProcess.command = ringCommand("set-ringer", ringSaveProcess.tone)
    ringSaveProcess.running = true
  }
  Timer {
    id: saveRingTimer
    interval: 120
    onTriggered: root.flushRing()
  }
  Process {
    id: ringSaveProcess
    property string tone: ""
    onExited: function(code) {
      if (code === 0 && root.ringToneToSave === tone) root.ringToneToSave = ""
      if (code !== 0 && !root.ringSavePending) root.ringMessage = "Could not save ringer settings."
      if (root.ringSavePending && !saveRingTimer.running) Qt.callLater(root.flushRing)
    }
  }
  Process {
    id: testRing
    onExited: function(code) {
      if (code !== 0) root.ringMessage = "Could not play the ringtone on the selected output."
    }
  }

  property var savedCodecs: []
  property var codecOrder: []
  property bool codecsEditable: false
  property bool codecApplyPending: false
  property string codecMessage: ""
  readonly property bool codecsChanged: codecOrder.join(",") !== savedCodecs.join(",")
  readonly property bool codecsBusy: codecsProcess.running || applyCodecsProcess.running

  function loadCodecs() {
    if (!codecsBusy) codecsProcess.running = true
  }
  function moveCodec(index, offset) {
    var order = codecOrder.slice()
    var other = index + offset
    if (other < 0 || other >= order.length) return
    order[index] = order[other]
    order[other] = codecOrder[index]
    codecOrder = order
    codecMessage = ""
  }
  function applyCodecs() {
    codecMessage = ""
    applyCodecsProcess.command =
        [dialerBin, "set-codecs", "--expected", savedCodecs.join(",")].concat(codecOrder)
    applyCodecsProcess.running = true
  }
  function choices(devices) {
    return devices.map(function(d) {
      return {value: d.name, label: d.description.replace(/^.*High Definition Audio /, "")}
    })
  }
  property string currentInput: ""
  property string currentOutput: ""

  readonly property bool isInCall: callState === "in_call" || callState === "calling"
  readonly property string tooltipStatus: registered 
    ? ("Phone (Ext " + (extension ? extension : "SIP") + " • Connected)") 
    : "Phone (Offline)"

  function open() {
    root.controller.show()
    refreshStatus()
    loadRecents()
    if (showAudioSettings) loadAudioDevices()
    if (showLogs) loadLogs()
  }

  function close() {
    root.controller.hide()
    root.showAudioSettings = false
    root.showCodecSettings = false
    root.showLogs = false
  }

  function toggle() {
    if (root.opened) close()
    else open()
  }

  function dial(number) {
    var target = (number || dialNumber).trim()
    if (!target || isInCall || dialProcess.running || hangupProcess.running) return
    root.endFailed = false
    dialProcess.command = [root.dialerBin, "dial", target]
    dialProcess.running = true
    root.connectedAudioCall = false
    root.ringing = false
    root.callState = "calling"
    root.activeCall = target
    root.callSeconds = 0
  }

  property bool endPending: false
  property bool endFailed: false

  function hangup() {
    if (endPending || hangupProcess.running) return
    endFailed = false
    endPending = true
    if (!dialProcess.running) hangupProcess.running = true
  }

  Process {
    id: dialProcess
    onExited: function(code) {
      if (root.endPending && code === 0) hangupProcess.running = true
      else {
        root.endPending = false
        root.refreshStatus()
      }
      root.loadRecents()
    }
  }

  Process {
    id: hangupProcess
    command: [root.dialerBin, "hangup"]
    onExited: function(code) {
      root.endFailed = code !== 0
      root.endPending = false
      root.refreshStatus()
    }
  }

  function answer() {
    Quickshell.execDetached([root.dialerBin, "answer"])
    root.callState = "in_call"
    Qt.callLater(refreshStatus)
  }

  function sendDtmf(digit) {
    Quickshell.execDetached([root.dialerBin, "dtmf", String(digit)])
  }

  function appendDigit(digit) {
    dialNumber += digit
    if (isInCall) {
      sendDtmf(digit)
    }
  }

  function backspace() {
    if (dialNumber.length > 0) {
      dialNumber = dialNumber.slice(0, -1)
    }
  }

  function clearNumber() {
    dialNumber = ""
  }

  function formatTime(secs) {
    var m = Math.floor(secs / 60)
    var s = secs % 60
    return (m < 10 ? "0" : "") + m + ":" + (s < 10 ? "0" : "") + s
  }

  function refreshStatus() {
    if (!statusProcess.running) {
      statusProcess.running = true
    }
  }

  function loadRecents() {
    if (!recentsProcess.running) {
      recentsProcess.running = true
    }
  }

  function loadAudioDevices() {
    if (!devicesProcess.running) {
      devicesProcess.ringRevision = ringRevision
      devicesProcess.running = true
    }
  }

  function loadLogs() {
    if (!logsProcess.running) {
      logsProcess.running = true
    }
  }

  function setAudioInput(name) {
    currentInput = name
    Quickshell.execDetached([root.dialerBin, "set-device", "--input", name])
  }

  function setAudioOutput(name) {
    currentOutput = name
    Quickshell.execDetached([root.dialerBin, "set-device", "--output", name])
  }

  function testAudio() {
    Quickshell.execDetached([root.dialerBin, "test-audio"])
  }

  function boostMic() {
    Quickshell.execDetached([root.dialerBin, "boost-mic", "80%"])
    Qt.callLater(loadAudioDevices)
  }

  // Periodic poll timer
  Timer {
    interval: 2000
    running: root.opened || root.isInCall
    repeat: true
    onTriggered: {
      root.refreshStatus()
      if (root.showLogs) root.loadLogs()
    }
  }

  // Call duration timer
  Timer {
    interval: 1000
    running: root.isInCall && root.connectedAudioCall
    repeat: true
    onTriggered: root.callSeconds += 1
  }

  // Status worker process
  Process {
    id: statusProcess
    running: false
    command: [root.dialerBin, "status"]
    stdout: StdioCollector {
      id: statusOut
      waitForEnd: true
      onStreamFinished: function() {
        try {
          var data = JSON.parse(statusOut.text)
          root.registered = data.registered === true
          if (dialProcess.running || root.endPending) return
          if (data.calls_count === 0 && data.calls_verified === true) {
            root.activeCall = ""
            root.callSeconds = 0
            root.endFailed = false
          } else if (root.isInCall && !data.calls_verified && data.service_active) {
            return
          }
          root.connectedAudioCall = data.connected === true
          root.ringing = data.ringing === true
          root.callState = data.state || "idle"
          root.extension = data.extension || ""
          root.server = data.server || ""
          root.lastMessage = data.last_message || ""
          root.isError = data.is_error === true
          if (data.active_call) {
            root.activeCall = data.active_call
          }
        } catch (e) {}
      }
    }
  }

  // Recents worker process
  Process {
    id: recentsProcess
    running: false
    command: [root.dialerBin, "recents"]
    stdout: StdioCollector {
      id: recentsOut
      waitForEnd: true
      onStreamFinished: function() {
        try {
          var list = JSON.parse(recentsOut.text)
          if (Array.isArray(list)) {
            root.recentList = list.slice(0, 4)
          }
        } catch (e) {}
      }
    }
  }

  // Audio devices worker process
  Process {
    id: devicesProcess
    property int ringRevision: 0
    running: false
    command: [root.dialerBin, "devices"]
    stdout: StdioCollector {
      id: devicesOut
      waitForEnd: true
      onStreamFinished: function() {
        try {
          var data = JSON.parse(devicesOut.text)
          root.ringTones = data.ring_tones || []
          if (devicesProcess.ringRevision === root.ringRevision &&
              !root.ringSavePending && !ringSaveProcess.running) {
            root.ringMode = data.ringer.mode
            root.ringVolume = data.ringer.volume
            root.ringTone = data.ringer.tone || ""
            root.ringToneToSave = ""
          }
          root.audioInputs = data.inputs || []
          root.audioOutputs = data.outputs || []
          root.currentInput = data.selected_input || ""
          root.currentOutput = data.selected_output || ""
        } catch (e) {}
      }
    }
  }

  Process {
    id: codecsProcess
    command: [root.dialerBin, "codecs"]
    stdout: StdioCollector {
      id: codecsOut
      waitForEnd: true
      onStreamFinished: function() {
        try {
          var data = JSON.parse(codecsOut.text)
          root.savedCodecs = data.codecs
          root.codecOrder = data.codecs.slice()
          root.codecsEditable = data.editable
          root.codecMessage = data.message
        } catch (e) {
          root.codecsEditable = false
          root.codecMessage = "Could not read codec settings."
        }
      }
    }
  }

  Process {
    id: applyCodecsProcess
    stdout: StdioCollector {
      id: applyCodecsOut
      waitForEnd: true
      onStreamFinished: function() {
        try {
          var result = JSON.parse(applyCodecsOut.text)
          if (result.saved || result.applied) {
            root.savedCodecs = root.codecOrder.slice()
            root.codecApplyPending = !result.applied && !result.ok
          }
          root.codecMessage = result.message
        } catch (e) {
          root.codecMessage = "Could not confirm the codec change. Reload the settings before retrying."
        }
        root.refreshStatus()
      }
    }
  }

  // Logs worker process
  Process {
    id: logsProcess
    running: false
    command: [root.dialerBin, "logs", "-n", "50"]
    stdout: StdioCollector {
      id: logsOut
      waitForEnd: true
      onStreamFinished: function() {
        root.logOutput = logsOut.text || "No logs available."
      }
    }
  }

  KeyboardPanel {
    id: panel
    focusTarget: settingsButton
    anchorItem: root.anchorItem
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: Style.space(390)
    contentHeight: Style.space(520)

    ColumnLayout {
      anchors.fill: parent
      anchors.margins: Style.spacing.popupPadding
      spacing: Style.space(10)

      // Header Bar
      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(8)

        Text {

          textFormat: Text.PlainText
          text: "󰏲"
          font.family: Style.font.family
          font.pixelSize: Style.font.title
          color: root.isInCall ? "#22c55e" : ShellTheme.Color.accent
        }

        ColumnLayout {
          Layout.fillWidth: true
          spacing: 1

          Text {

            textFormat: Text.PlainText
            text: "SIP Softphone"
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
            color: ShellTheme.Color.foreground
          }

          RowLayout {
            spacing: Style.space(4)

            Rectangle {
              width: 7
              height: 7
              radius: 4
              color: root.isInCall ? "#3b82f6" : (root.registered ? "#22c55e" : "#ef4444")
            }

            Text {

              textFormat: Text.PlainText
              text: root.isInCall 
                ? (root.connectedAudioCall ? "In Call (" + root.formatTime(root.callSeconds) + ")" : root.callLabel)
                : (root.registered ? ("Ext " + (root.extension ? root.extension : "SIP") + " • Connected") : "Offline")
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              color: Qt.darker(ShellTheme.Color.foreground, 1.4)
            }
          }
        }

        // Logs Toggle Button
        Button {
          iconText: "📜"
          text: ""
          tooltipText: root.showLogs ? "Show Dialpad" : "SIP & Call Logs"
          selected: root.showLogs
          fontSize: Style.font.caption
          onClicked: {
            root.showLogs = !root.showLogs
            if (root.showLogs) {
              root.showAudioSettings = false
              root.showCodecSettings = false
              root.loadLogs()
            }
          }
        }

        // Audio Settings Toggle Button
        Button {
          id: settingsButton
          focusable: true
          iconText: ""
          text: root.showAudioSettings ? "Dialpad" : "Settings"
          tooltipText: root.showAudioSettings ? "Show Dialpad" : "Audio Settings"
          selected: root.showAudioSettings
          fontSize: Style.font.caption
          onClicked: {
            root.showAudioSettings = !root.showAudioSettings
            root.showCodecSettings = false
            if (root.showAudioSettings) {
              root.showLogs = false
              root.loadAudioDevices()
            }
          }
        }

        // Refresh button
        Button {
          iconText: ""
          text: ""
          tooltipText: "Refresh status"
          fontSize: Style.font.caption
          onClicked: {
            root.refreshStatus()
            if (root.showLogs) root.loadLogs()
            if (root.showCodecSettings) root.loadCodecs()
            else if (root.showAudioSettings) root.loadAudioDevices()
          }
        }
      }

      // ----------------------------------------------------
      // VIEW A: AUDIO SETTINGS DRAWER (When showAudioSettings is true)
      // ----------------------------------------------------
      ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.showAudioSettings && !root.showCodecSettings
        spacing: Style.space(8)

        RowLayout {
          Layout.fillWidth: true
          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: "Audio Settings"
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
            color: ShellTheme.Color.foreground
          }
          Button {
            text: "Codec Priority"
            fontSize: Style.font.caption
            onClicked: {
              root.showCodecSettings = true
              root.loadCodecs()
            }
          }
        }

        Dropdown {
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          label: "Microphone"
          value: root.currentInput
          options: root.choices(root.audioInputs)
          onChanged: function(name) { root.setAudioInput(name) }
        }

        Dropdown {
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          label: "Call audio"
          value: root.currentOutput
          options: root.choices(root.audioOutputs)
          onChanged: function(name) { root.setAudioOutput(name) }
        }

        Dropdown {
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          label: "Incoming ringer"
          value: root.ringMode
          options: [
            {value: "both", label: "Laptop speakers + headset"},
            {value: "speaker", label: "Laptop speakers only"},
            {value: "headset", label: "Headset only"},
            {value: "default", label: "System default"}
          ]
          onChanged: function(mode) { root.ringMode = mode; root.saveRing() }
        }

        Dropdown {
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          label: "Ringtone"
          value: root.ringTone
          options: root.ringTones
          onChanged: function(tone) {
            root.ringTone = tone
            root.ringToneToSave = tone
            root.saveRing()
          }
        }

        RowLayout {
          Layout.fillWidth: true
          Text {
            textFormat: Text.PlainText
            text: "Ringer volume"
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            color: ShellTheme.Color.foreground
          }
          PanelSlider {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.preferredWidth: Style.space(120)
            minimum: 0
            maximum: 100
            integer: true
            step: 1
            value: root.ringVolume
            onMoved: function(v) { root.ringVolume = Math.round(v); root.saveRing() }
            onReleased: function(v) { root.ringVolume = Math.round(v); root.saveRing() }
          }
          Text {
            textFormat: Text.PlainText
            text: root.ringVolume + "%"
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            color: ShellTheme.Color.foreground
          }
        }

        Button {
          Layout.fillWidth: true
          text: testRing.running ? "Testing…" : "Test Ringer"
          fontSize: Style.font.caption
          enabled: !testRing.running
          onClicked: {
            root.ringMessage = ""
            testRing.command = root.ringCommand("test-ringer", root.ringTone)
            testRing.running = true
          }
        }
        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          visible: root.ringMessage !== ""
          text: root.ringMessage
          wrapMode: Text.Wrap
          color: ShellTheme.Color.warning
          font.pixelSize: Style.font.caption
        }

        Item { Layout.fillHeight: true }

        // Actions: Test Speaker & Boost Mic
        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(6)

          Button {
            Layout.fillWidth: true
            iconText: "󰕾"
            text: "Test Audio"
            fontSize: Style.font.caption
            onClicked: root.testAudio()
          }

          Button {
            Layout.fillWidth: true
            iconText: "󰍬"
            text: "Boost Mic (80%)"
            fontSize: Style.font.caption
            onClicked: root.boostMic()
          }
        }

        Button {
          Layout.fillWidth: true
          iconText: ""
          text: "Back to Dialpad"
          fontSize: Style.font.body
          onClicked: root.showAudioSettings = false
        }
      }

      ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.showAudioSettings && root.showCodecSettings
        spacing: Style.space(8)

        Text {
          text: "Codec Priority"
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
          color: ShellTheme.Color.foreground
        }

        Flickable {
          id: codecList
          Layout.fillWidth: true
          Layout.fillHeight: true
          contentWidth: width
          contentHeight: codecRows.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

          ColumnLayout {
            id: codecRows
            width: codecList.width - Style.space(8)
            spacing: Style.space(6)

            Repeater {
              model: root.codecOrder

              RowLayout {
                id: codecRow
                required property string modelData
                required property int index
                Layout.fillWidth: true

                Text {
                  Layout.fillWidth: true
                  Layout.minimumWidth: 0
                  textFormat: Text.PlainText
                  text: codecRow.modelData
                  elide: Text.ElideRight
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  color: ShellTheme.Color.foreground
                }
                Button {
                  text: "Up"
                  fontSize: Style.font.caption
                  enabled: root.codecsEditable && !root.codecsBusy && codecRow.index > 0
                  onClicked: root.moveCodec(codecRow.index, -1)
                }
                Button {
                  text: "Down"
                  fontSize: Style.font.caption
                  enabled: root.codecsEditable && !root.codecsBusy && codecRow.index < root.codecOrder.length - 1
                  onClicked: root.moveCodec(codecRow.index, 1)
                }
              }
            }
          }
        }

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: root.codecMessage || (root.isInCall ? "Wait for the call to end before applying." : "")
          visible: text !== ""
          wrapMode: Text.Wrap
          font.pixelSize: Style.font.caption
          color: ShellTheme.Color.foreground
        }

        Button {
          Layout.fillWidth: true
          text: applyCodecsProcess.running ? "Applying…" : "Apply (Restart SIP)"
          fontSize: Style.font.caption
          enabled: root.codecsEditable && !root.codecsBusy && !root.isInCall &&
                   (root.codecsChanged || root.codecApplyPending)
          onClicked: root.applyCodecs()
        }
        Button {
          Layout.fillWidth: true
          text: "Back to Audio Settings"
          fontSize: Style.font.body
          onClicked: root.showCodecSettings = false
        }
      }

      // ----------------------------------------------------
      // VIEW B: LOGS DRAWER (When showLogs is true)
      // ----------------------------------------------------
      ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.showLogs
        spacing: Style.space(8)

        RowLayout {
          Layout.fillWidth: true
          Text {
            textFormat: Text.PlainText
            text: "SIP & Engine Logs"
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
            color: ShellTheme.Color.foreground
            Layout.fillWidth: true
          }

          Button {
            iconText: ""
            text: "Refresh"
            fontSize: Style.font.caption
            onClicked: root.loadLogs()
          }
        }

        Rectangle {
          Layout.fillWidth: true
          Layout.fillHeight: true
          radius: Style.cornerRadius
          color: Style.controlFill(false, false, ShellTheme.Color.foreground, ShellTheme.Color.accent)
          border.width: 1
          border.color: ShellTheme.Color.popups.border

          Flickable {
            id: logFlick
            anchors.fill: parent
            anchors.margins: Style.space(6)
            contentWidth: width
            contentHeight: logText.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            TextEdit {
              id: logText
              width: logFlick.width
              text: root.logOutput
              readOnly: true
              selectByMouse: true
              wrapMode: TextEdit.WrapAnywhere
              font.family: "monospace"
              font.pixelSize: Style.space(9)
              color: ShellTheme.Color.foreground
            }
          }
        }

        Button {
          Layout.fillWidth: true
          iconText: ""
          text: "Back to Dialpad"
          fontSize: Style.font.body
          onClicked: root.showLogs = false
        }
      }

      // ----------------------------------------------------
      // VIEW C: STANDARD DIALPAD (When both drawers are false)
      // ----------------------------------------------------
      ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: !root.showAudioSettings && !root.showLogs
        spacing: Style.space(8)

        // Active Call Banner (if in call)
        Rectangle {
          Layout.fillWidth: true
          height: Style.space(36)
          visible: root.isInCall
          radius: Style.cornerRadius
          color: Qt.rgba(0.14, 0.77, 0.37, 0.15)
          border.width: 1
          border.color: "#22c55e"

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(10)

            Text {

              textFormat: Text.PlainText
              text: root.callLabel + " · " + (root.activeCall || root.dialNumber)
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              color: ShellTheme.Color.foreground
              Layout.fillWidth: true
              elide: Text.ElideRight
            }

            Text {

              textFormat: Text.PlainText
              text: root.formatTime(root.callSeconds)
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              font.bold: true
              color: "#22c55e"
            }
          }
        }

        // Call State / Error Notice Banner
        Rectangle {
          Layout.fillWidth: true
          height: Style.space(34)
          visible: !root.isInCall && root.lastMessage !== ""
          radius: Style.cornerRadius
          color: root.isError ? Qt.rgba(0.94, 0.27, 0.27, 0.15) : Qt.rgba(0.23, 0.51, 0.96, 0.15)
          border.width: 1
          border.color: root.isError ? "#ef4444" : "#3b82f6"

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(8)
            anchors.rightMargin: Style.space(8)
            spacing: Style.space(6)

            Text {

              textFormat: Text.PlainText
              text: root.isError ? "⚠" : "ℹ"
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              color: root.isError ? "#ef4444" : "#3b82f6"
              font.bold: true
            }

            Text {

              textFormat: Text.PlainText
              text: root.lastMessage
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              color: ShellTheme.Color.foreground
              Layout.fillWidth: true
              elide: Text.ElideRight
            }

            Button {
              text: "Logs"
              iconText: "📜"
              fontSize: Style.space(9)
              onClicked: {
                root.showLogs = true
                root.showAudioSettings = false
                root.loadLogs()
              }
            }
          }
        }

        // Number Display & Backspace Field
        Rectangle {
          Layout.fillWidth: true
          height: Style.space(42)
          radius: Style.cornerRadius
          color: Style.controlFill(false, false, ShellTheme.Color.foreground, ShellTheme.Color.accent)
          border.width: 1
          border.color: ShellTheme.Color.popups.border

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(6)
            spacing: Style.space(6)

            TextInput {
              id: numberInput
              Layout.fillWidth: true
              text: root.dialNumber
              font.family: Style.font.family
              font.pixelSize: Style.font.title
              font.bold: true
              color: ShellTheme.Color.foreground
              selectByMouse: true
              clip: true
              onTextChanged: root.dialNumber = text
              onAccepted: root.dial(root.dialNumber)

              Text {

                textFormat: Text.PlainText
                visible: numberInput.text === ""
                text: "Enter number or ext..."
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                color: Qt.darker(ShellTheme.Color.foreground, 1.8)
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            Button {
              visible: root.dialNumber.length > 0
              text: ""
              iconText: ""
              tooltipText: "Backspace"
              fontSize: Style.font.body
              onClicked: root.backspace()
            }

            Button {
              visible: root.dialNumber.length > 0
              text: ""
              iconText: "󰅖"
              tooltipText: "Clear"
              fontSize: Style.font.body
              onClicked: root.clearNumber()
            }
          }
        }

        // Dialpad Grid (3 columns x 4 rows)
        GridLayout {
          Layout.fillWidth: true
          columns: 3
          rowSpacing: Style.space(6)
          columnSpacing: Style.space(6)

          Repeater {
            model: [
              { digit: "1", sub: "" },
              { digit: "2", sub: "ABC" },
              { digit: "3", sub: "DEF" },
              { digit: "4", sub: "GHI" },
              { digit: "5", sub: "JKL" },
              { digit: "6", sub: "MNO" },
              { digit: "7", sub: "PQRS" },
              { digit: "8", sub: "TUV" },
              { digit: "9", sub: "WXYZ" },
              { digit: "*", sub: "" },
              { digit: "0", sub: "+" },
              { digit: "#", sub: "" }
            ]

            delegate: Rectangle {
              Layout.fillWidth: true
              height: Style.space(46)
              radius: Style.cornerRadius
              color: padMouse.pressed ? Style.pressedFillFor(ShellTheme.Color.foreground, ShellTheme.Color.accent)
                    : (padMouse.containsMouse ? Style.hoverFillFor(ShellTheme.Color.foreground, ShellTheme.Color.accent) : "transparent")
              border.width: 1
              border.color: ShellTheme.Color.popups.border

              ColumnLayout {
                anchors.centerIn: parent
                spacing: 0

                Text {

                  textFormat: Text.PlainText
                  text: modelData.digit
                  font.family: Style.font.family
                  font.pixelSize: Style.font.title
                  font.bold: true
                  color: ShellTheme.Color.foreground
                  Layout.alignment: Qt.AlignHCenter
                }

                Text {

                  textFormat: Text.PlainText
                  visible: modelData.sub !== ""
                  text: modelData.sub
                  font.family: Style.font.family
                  font.pixelSize: Style.space(9)
                  color: Qt.darker(ShellTheme.Color.foreground, 1.6)
                  Layout.alignment: Qt.AlignHCenter
                }
              }

              MouseArea {
                id: padMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.appendDigit(modelData.digit)
              }
            }
          }
        }

        // Call / End Action Button
        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(8)

          // Green Call Button
          Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: Style.space(42)
            visible: !root.isInCall
            radius: Style.cornerRadius
            color: callMouse.pressed ? "#15803d" : (callMouse.containsMouse ? "#16a34a" : "#22c55e")

            RowLayout {
              anchors.centerIn: parent
              spacing: Style.space(8)

              Text {

                textFormat: Text.PlainText
                text: "󰏲"
                font.family: Style.font.family
                font.pixelSize: Style.font.title
                color: "white"
              }

              Text {

                textFormat: Text.PlainText
                text: "Call"
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                font.bold: true
                color: "white"
              }
            }

            MouseArea {
              id: callMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.dial(root.dialNumber)
            }
          }

          // Red End Call Button
          Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: Style.space(42)
            visible: root.isInCall
            radius: Style.cornerRadius
            color: endMouse.pressed ? "#b91c1c" : (endMouse.containsMouse ? "#dc2626" : "#ef4444")

            RowLayout {
              anchors.centerIn: parent
              spacing: Style.space(8)

              Text {

                textFormat: Text.PlainText
                text: "󰏲"
                font.family: Style.font.family
                font.pixelSize: Style.font.title
                color: "white"
              }

              Text {

                textFormat: Text.PlainText
                text: root.endPending ? "Ending…" : (root.endFailed ? "Retry hang-up" : "End Call")
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                font.bold: true
                color: "white"
              }
            }

            MouseArea {
              id: endMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.hangup()
            }
          }
        }

        // Recent Calls strip
        ColumnLayout {
          Layout.fillWidth: true
          visible: !root.isInCall && root.recentList.length > 0
          spacing: Style.space(4)

          Text {

            textFormat: Text.PlainText
            text: "Recent Calls"
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
            color: Qt.darker(ShellTheme.Color.foreground, 1.5)
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: Style.space(4)

            Repeater {
              model: root.recentList

              delegate: Rectangle {
                Layout.fillWidth: true
                height: Style.space(26)
                radius: Style.cornerRadius
                color: recMouse.containsMouse ? Style.hoverFillFor(ShellTheme.Color.foreground, ShellTheme.Color.accent) : "transparent"
                border.width: 1
                border.color: ShellTheme.Color.popups.border

                Text {

                  textFormat: Text.PlainText
                  anchors.centerIn: parent
                  text: modelData.number
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  color: ShellTheme.Color.foreground
                  elide: Text.ElideRight
                }

                MouseArea {
                  id: recMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: {
                    root.dialNumber = modelData.number
                    root.dial(modelData.number)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
