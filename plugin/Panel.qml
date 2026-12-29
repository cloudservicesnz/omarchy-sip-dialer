import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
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
  readonly property string callLabel: onHold ? "On Hold" : (connectedAudioCall ? "Connected" : (ringing ? "Ringing" : "Connecting"))
  property var recentList: []
  property var activeCalls: []
  property bool muted: false
  property bool onHold: false
  property bool recording: false
  property bool attTransferActive: false
  property bool conferenceActive: false
  property bool dndEnabled: false
  property int mwiNew: 0
  property int mwiOld: 0
  property string transferMode: ""
  property string pbxDndOn: "*78"
  property string pbxDndOff: "*79"
  property string pbxRecord: "*2"
  property string pbxPark: "*5900"
  property string pbxPickup: "**"
  property string pbxVoicemail: "*97"
  property string pbxMessage: ""

  // Drawer states
  property bool showAudioSettings: false
  property bool showPbxSettings: false
  property bool showLogs: false
  property string logOutput: "Loading logs..."
  property string lastMessage: ""
  property bool isError: false

  // Audio settings state
  property var audioInputs: []
  property var audioOutputs: []
  property string currentInput: ""
  property string currentOutput: ""

  readonly property bool isInCall: callState === "in_call" || callState === "calling"
  readonly property string tooltipStatus: {
    var base = registered
      ? ("Phone (Ext " + (extension ? extension : "SIP") + " • Connected)")
      : "Phone (Offline)"
    if (dndEnabled) base += " • DND"
    if (mwiNew > 0) base += " • " + mwiNew + " VM"
    return base
  }

  function runPbxAction(args) {
    if (pbxActionProcess.running) return
    pbxActionProcess.command = [root.dialerBin].concat(args)
    pbxActionProcess.running = true
  }

  function toggleDnd() {
    root.dndEnabled = !root.dndEnabled
    runPbxAction(["dnd", root.dndEnabled ? "on" : "off"])
  }

  function toggleMute() {
    runPbxAction(["mute", "toggle"])
  }

  function toggleHold(target) {
    var cmd = ["hold", "toggle"]
    if (target) cmd.push("--target", String(target))
    runPbxAction(cmd)
  }

  function swapCall(target) {
    var cmd = ["swap"]
    if (target) cmd.push(String(target))
    runPbxAction(cmd)
  }

  function startTransferMode(mode) {
    root.transferMode = (root.transferMode === mode) ? "" : mode
    // Target is entered in the dialpad input above.
  }

  function submitTransfer(target) {
    var dest = (target || root.dialNumber).trim()
    if (!dest) return
    var action = root.transferMode === "attended" ? "att-transfer" : "transfer"
    root.transferMode = ""
    root.dialNumber = ""
    runPbxAction([action, dest])
  }

  function completeTransfer() {
    runPbxAction(["complete-transfer"])
  }

  function abortTransfer() {
    runPbxAction(["abort-transfer"])
  }

  function startConference() {
    runPbxAction(["conference"])
  }

  function toggleRecord() {
    runPbxAction(["record"])
  }

  function parkCall() {
    runPbxAction(["park"])
  }

  function pickupCall() {
    var ext = root.dialNumber.trim()
    if (ext) {
      root.dialNumber = ""
      runPbxAction(["pickup", ext])
    } else {
      runPbxAction(["pickup"])
    }
  }

  function dialVoicemail() {
    runPbxAction(["voicemail"])
  }

  function hangupCall(target) {
    if (target) {
      runPbxAction(["hangup", String(target)])
    } else {
      root.hangup()
    }
  }

  function loadPbxCodes() {
    if (!pbxCodesProcess.running) {
      pbxCodesProcess.running = true
    }
  }

  function savePbxCodes() {
    if (pbxSaveProcess.running) return
    pbxMessage = ""
    pbxSaveProcess.command = [
      root.dialerBin, "set-pbx-codes",
      "--dnd-on", root.pbxDndOn,
      "--dnd-off", root.pbxDndOff,
      "--record", root.pbxRecord,
      "--park", root.pbxPark,
      "--pickup", root.pbxPickup,
      "--voicemail", root.pbxVoicemail
    ]
    pbxSaveProcess.running = true
  }

  function handleSpeedDialClick(number) {
    if (root.isInCall && root.transferMode !== "") {
      root.submitTransfer(number)
    } else {
      root.dial(number)
    }
  }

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
    root.showPbxSettings = false
    root.showLogs = false
    root.transferMode = ""
  }

  function toggle() {
    if (root.opened) close()
    else open()
  }

  function dial(number) {
    var target = (number || dialNumber).trim()
    if (!target) return
    Quickshell.execDetached([root.dialerBin, "dial", target])
    root.callState = "calling"
    root.activeCall = target
    root.callSeconds = 0
    Qt.callLater(refreshStatus)
    loadRecents()
  }

  function hangup() {
    Quickshell.execDetached([root.dialerBin, "hangup"])
    root.callState = "idle"
    root.activeCall = ""
    root.callSeconds = 0
    Qt.callLater(refreshStatus)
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
    running: root.isInCall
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
          root.callState = data.state || "idle"
          root.extension = data.extension || ""
          root.server = data.server || ""
          root.lastMessage = data.last_message || ""
          root.isError = data.is_error === true
          root.activeCalls = Array.isArray(data.calls) ? data.calls : []
          root.muted = data.muted === true
          root.onHold = data.hold === true
          root.recording = data.recording === true
          root.attTransferActive = data.att_transfer_active === true
          root.conferenceActive = data.conference_active === true
          root.dndEnabled = data.dnd === true
          root.mwiNew = typeof data.mwi_new === "number" ? data.mwi_new : 0
          root.mwiOld = typeof data.mwi_old === "number" ? data.mwi_old : 0
          if (data.calls_count === 0) {
            root.transferMode = ""
          }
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
    running: false
    command: [root.dialerBin, "devices"]
    stdout: StdioCollector {
      id: devicesOut
      waitForEnd: true
      onStreamFinished: function() {
        try {
          var data = JSON.parse(devicesOut.text)
          root.audioInputs = data.inputs || []
          root.audioOutputs = data.outputs || []
          root.currentInput = data.selected_input || ""
          root.currentOutput = data.selected_output || ""
        } catch (e) {}
      }
    }
  }

  Process {
    id: pbxActionProcess
    running: false
    onExited: function() {
      root.refreshStatus()
    }
  }

  Process {
    id: pbxCodesProcess
    running: false
    command: [root.dialerBin, "pbx-codes"]
    stdout: StdioCollector {
      id: pbxCodesOut
      waitForEnd: true
      onStreamFinished: function() {
        try {
          var data = JSON.parse(pbxCodesOut.text)
          if (data.ok && data.codes) {
            root.pbxDndOn = data.codes.dnd_on || ""
            root.pbxDndOff = data.codes.dnd_off || ""
            root.pbxRecord = data.codes.record || ""
            root.pbxPark = data.codes.park || ""
            root.pbxPickup = data.codes.pickup || ""
            root.pbxVoicemail = data.codes.voicemail || ""
          }
        } catch (e) {}
      }
    }
  }

  Process {
    id: pbxSaveProcess
    running: false
    stdout: StdioCollector {
      id: pbxSaveOut
      waitForEnd: true
      onStreamFinished: function() {
        try {
          var data = JSON.parse(pbxSaveOut.text)
          root.pbxMessage = data.ok ? "PBX codes saved." : (data.error || "Could not save PBX codes.")
        } catch (e) {
          root.pbxMessage = "Could not save PBX codes."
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
    anchorItem: root.anchorItem
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: Style.space(360)
    contentHeight: root.isInCall ? Style.space(620) : Style.space(560)

    ColumnLayout {
      anchors.fill: parent
      anchors.margins: Style.spacing.popupPadding
      spacing: Style.space(10)

      // Header Bar
      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(8)

        Text {
          text: "󰏲"
          font.family: Style.font.family
          font.pixelSize: Style.font.title
          color: root.isInCall ? "#22c55e" : Color.accent
        }

        ColumnLayout {
          Layout.fillWidth: true
          spacing: 1

          Text {
            text: "SIP Softphone"
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
            color: Color.foreground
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
              text: root.isInCall 
                ? ("In Call (" + root.formatTime(root.callSeconds) + ")")
                : (root.registered ? ("Ext " + (root.extension ? root.extension : "SIP") + " • Connected") : "Offline")
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              color: Qt.darker(Color.foreground, 1.4)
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
              root.loadLogs()
            }
          }
        }

        // Audio Settings Toggle Button
        Button {
          iconText: ""
          text: ""
          tooltipText: root.showAudioSettings ? "Show Dialpad" : "Audio Device Settings"
          selected: root.showAudioSettings
          fontSize: Style.font.caption
          onClicked: {
            root.showAudioSettings = !root.showAudioSettings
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
            if (root.showAudioSettings) root.loadAudioDevices()
          }
        }
      }

      // ----------------------------------------------------
      // VIEW A: AUDIO SETTINGS DRAWER (When showAudioSettings is true)
      // ----------------------------------------------------
      ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.showAudioSettings && !root.showPbxSettings
        spacing: Style.space(8)

        RowLayout {
          Layout.fillWidth: true
          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: "Audio Devices"
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
            color: Color.foreground
          }
          Button {
            text: "PBX Codes"
            fontSize: Style.font.caption
            onClicked: {
              root.showPbxSettings = true
              root.pbxMessage = ""
              root.loadPbxCodes()
            }
          }
        }

        // Microphone Section
        Text {
          text: "󰍬 Microphone (Input)"
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          font.bold: true
          color: Color.accent
        }

        Repeater {
          model: root.audioInputs

          delegate: Rectangle {
            Layout.fillWidth: true
            height: Style.space(34)
            radius: Style.cornerRadius
            color: (root.currentInput === modelData.name) 
              ? Style.selectedFillFor(Color.foreground, Color.accent)
              : (inMouse.containsMouse ? Style.hoverFillFor(Color.foreground, Color.accent) : "transparent")
            border.width: 1
            border.color: (root.currentInput === modelData.name) ? Color.accent : Color.popups.border

            RowLayout {
              anchors.fill: parent
              anchors.leftMargin: Style.space(8)
              anchors.rightMargin: Style.space(8)

              Text {
                text: root.currentInput === modelData.name ? "✓" : " "
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                color: Color.accent
                font.bold: true
              }

              Text {
                text: modelData.description
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                color: Color.foreground
                Layout.fillWidth: true
                elide: Text.ElideRight
              }

              Text {
                text: modelData.volume
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                color: Qt.darker(Color.foreground, 1.5)
              }
            }

            MouseArea {
              id: inMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.setAudioInput(modelData.name)
            }
          }
        }

        // Speaker / Output Section
        Text {
          text: "󰕾 Speaker / Headset (Output)"
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          font.bold: true
          color: Color.accent
        }

        Repeater {
          model: root.audioOutputs

          delegate: Rectangle {
            Layout.fillWidth: true
            height: Style.space(34)
            radius: Style.cornerRadius
            color: (root.currentOutput === modelData.name) 
              ? Style.selectedFillFor(Color.foreground, Color.accent)
              : (outMouse.containsMouse ? Style.hoverFillFor(Color.foreground, Color.accent) : "transparent")
            border.width: 1
            border.color: (root.currentOutput === modelData.name) ? Color.accent : Color.popups.border

            RowLayout {
              anchors.fill: parent
              anchors.leftMargin: Style.space(8)
              anchors.rightMargin: Style.space(8)

              Text {
                text: root.currentOutput === modelData.name ? "✓" : " "
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                color: Color.accent
                font.bold: true
              }

              Text {
                text: modelData.description
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                color: Color.foreground
                Layout.fillWidth: true
                elide: Text.ElideRight
              }

              Text {
                text: modelData.volume
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                color: Qt.darker(Color.foreground, 1.5)
              }
            }

            MouseArea {
              id: outMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.setAudioOutput(modelData.name)
            }
          }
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

      // ----------------------------------------------------
      // VIEW A2: PBX CODES SETTINGS DRAWER
      // ----------------------------------------------------
      ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.showAudioSettings && root.showPbxSettings
        spacing: Style.space(6)

        Text {
          textFormat: Text.PlainText
          text: "PBX Feature Codes"
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
          color: Color.foreground
        }

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: "FusionPBX defaults shown. Leave any field blank to disable that code."
          wrapMode: Text.Wrap
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          color: Qt.darker(Color.foreground, 1.5)
        }

        GridLayout {
          Layout.fillWidth: true
          columns: 2
          rowSpacing: Style.space(6)
          columnSpacing: Style.space(8)

          Text { text: "DND On"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxDndOn; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxDndOn = text
            }
          }

          Text { text: "DND Off"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxDndOff; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxDndOff = text
            }
          }

          Text { text: "Record DTMF"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxRecord; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxRecord = text
            }
          }

          Text { text: "Park Code"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxPark; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxPark = text
            }
          }

          Text { text: "Pickup Prefix"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxPickup; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxPickup = text
            }
          }

          Text { text: "Voicemail"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxVoicemail; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxVoicemail = text
            }
          }
        }

        Text {
          Layout.fillWidth: true
          visible: root.pbxMessage !== ""
          textFormat: Text.PlainText
          text: root.pbxMessage
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          color: Color.foreground
        }

        Item { Layout.fillHeight: true }

        Button {
          Layout.fillWidth: true
          text: pbxSaveProcess.running ? "Saving…" : "Save PBX Codes"
          fontSize: Style.font.caption
          enabled: !pbxSaveProcess.running
          onClicked: root.savePbxCodes()
        }

        Button {
          Layout.fillWidth: true
          text: "Back to Audio Settings"
          fontSize: Style.font.body
          onClicked: root.showPbxSettings = false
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
            text: "SIP & Engine Logs"
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
            color: Color.foreground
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
          color: Style.controlFill(false, false, Color.foreground, Color.accent)
          border.width: 1
          border.color: Color.popups.border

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
              color: Color.foreground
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
          color: root.onHold ? Qt.rgba(0.96, 0.62, 0.04, 0.16) : Qt.rgba(0.14, 0.77, 0.37, 0.15)
          border.width: 1
          border.color: root.onHold ? "#f59e0b" : "#22c55e"

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(10)

            Text {
              textFormat: Text.PlainText
              text: root.callLabel + (root.conferenceActive ? " (Conf)" : "") + " · " + (root.activeCall || root.dialNumber)
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              color: Color.foreground
              Layout.fillWidth: true
              elide: Text.ElideRight
            }

            Rectangle {
              visible: root.recording
              width: recBadgeText.implicitWidth + Style.space(8)
              height: Style.space(18)
              radius: Style.space(4)
              color: "#dc2626"
              Text {
                id: recBadgeText
                anchors.centerIn: parent
                text: "REC"
                font.family: Style.font.family
                font.pixelSize: Style.space(9)
                font.bold: true
                color: "white"
              }
            }

            Text {
              text: root.formatTime(root.callSeconds)
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              font.bold: true
              color: root.onHold ? "#f59e0b" : "#22c55e"
            }
          }
        }

        // Multi-call List (when 2+ calls are active)
        ColumnLayout {
          Layout.fillWidth: true
          visible: root.activeCalls.length > 1
          spacing: Style.space(4)

          Repeater {
            model: root.activeCalls

            Rectangle {
              Layout.fillWidth: true
              height: Style.space(30)
              radius: Style.cornerRadius
              color: modelData.selected
                ? Style.hoverFillFor(Color.foreground, Color.accent)
                : "transparent"
              border.width: 1
              border.color: modelData.selected ? Color.accent : Color.popups.border

              RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Style.space(6)
                anchors.rightMargin: Style.space(6)
                spacing: Style.space(4)

                Text {
                  Layout.fillWidth: true
                  textFormat: Text.PlainText
                  text: "L" + modelData.line + " · " + (modelData.peer_short || modelData.peer)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  font.bold: modelData.selected
                  color: Color.foreground
                  elide: Text.ElideRight
                }

                Text {
                  textFormat: Text.PlainText
                  text: modelData.hold ? "Held" : (modelData.state === "established" ? "Live" : "Ringing")
                  font.family: Style.font.family
                  font.pixelSize: Style.space(9)
                  color: modelData.hold ? "#f59e0b" : (modelData.state === "established" ? "#22c55e" : "#3b82f6")
                }

                Button {
                  text: modelData.selected ? "Active" : "Swap"
                  fontSize: Style.space(9)
                  enabled: !modelData.selected
                  onClicked: root.swapCall(modelData.line)
                }

                Button {
                  text: "End"
                  fontSize: Style.space(9)
                  onClicked: root.hangupCall(modelData.id)
                }
              }
            }
          }
        }

        // Attended Transfer Active Bar
        Rectangle {
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(34)
          visible: root.attTransferActive
          radius: Style.cornerRadius
          color: Qt.rgba(0.23, 0.51, 0.96, 0.16)
          border.width: 1
          border.color: "#3b82f6"

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(8)
            anchors.rightMargin: Style.space(8)
            spacing: Style.space(6)

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: "Attended transfer ready"
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              color: Color.foreground
              elide: Text.ElideRight
            }

            Button {
              text: "Complete Xfer"
              fontSize: Style.space(9)
              onClicked: root.completeTransfer()
            }

            Button {
              text: "Cancel"
              fontSize: Style.space(9)
              onClicked: root.abortTransfer()
            }
          }
        }

        // Transfer Target Prompt Bar
        Rectangle {
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(34)
          visible: root.isInCall && root.transferMode !== ""
          radius: Style.cornerRadius
          color: Qt.rgba(0.23, 0.51, 0.96, 0.15)
          border.width: 1
          border.color: "#3b82f6"

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(8)
            anchors.rightMargin: Style.space(8)
            spacing: Style.space(6)

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: (root.transferMode === "attended" ? "Attended Xfer:" : "Transfer to:") + " enter target number above"
              font.family: Style.font.family
              font.pixelSize: Style.space(10)
              color: Color.foreground
              elide: Text.ElideRight
            }

            Button {
              text: root.transferMode === "attended" ? "Dial" : "Send"
              fontSize: Style.space(9)
              enabled: root.dialNumber.trim() !== ""
              onClicked: root.submitTransfer(root.dialNumber)
            }

            Button {
              text: "Cancel"
              fontSize: Style.space(9)
              onClicked: root.transferMode = ""
            }
          }
        }

        // Idle PBX Quick Strip (DND / Voicemail / Pickup)
        RowLayout {
          Layout.fillWidth: true
          visible: !root.isInCall
          spacing: Style.space(6)

          Button {
            Layout.fillWidth: true
            text: root.dndEnabled ? "DND: On" : "DND"
            selected: root.dndEnabled
            tooltipText: root.dndEnabled ? "Disable Do Not Disturb" : "Enable Do Not Disturb"
            fontSize: Style.font.caption
            onClicked: root.toggleDnd()
          }

          Button {
            Layout.fillWidth: true
            text: root.mwiNew > 0 ? ("VM (" + root.mwiNew + ")") : "Voicemail"
            selected: root.mwiNew > 0
            tooltipText: root.mwiNew > 0 ? (root.mwiNew + " new voicemail(s) • Click to dial") : "Dial Voicemail"
            fontSize: Style.font.caption
            onClicked: root.dialVoicemail()
          }

          Button {
            Layout.fillWidth: true
            text: "Pickup"
            tooltipText: "Dial pickup code (optionally type extension first)"
            fontSize: Style.font.caption
            onClicked: root.pickupCall()
          }
        }

        // In-Call PBX Action Grid (2 rows)
        ColumnLayout {
          Layout.fillWidth: true
          visible: root.isInCall
          spacing: Style.space(4)

          RowLayout {
            Layout.fillWidth: true
            spacing: Style.space(4)

            Button {
              Layout.fillWidth: true
              text: root.muted ? "Muted" : "Mute"
              selected: root.muted
              fontSize: Style.font.caption
              onClicked: root.toggleMute()
            }

            Button {
              Layout.fillWidth: true
              text: root.onHold ? "Resume" : "Hold"
              selected: root.onHold
              fontSize: Style.font.caption
              onClicked: root.toggleHold("")
            }

            Button {
              Layout.fillWidth: true
              text: root.recording ? "REC" : "Record"
              selected: root.recording
              tooltipText: "Send PBX recording DTMF toggle"
              fontSize: Style.font.caption
              onClicked: root.toggleRecord()
            }

            Button {
              Layout.fillWidth: true
              text: "Park"
              tooltipText: "Blind transfer call to park code"
              fontSize: Style.font.caption
              onClicked: root.parkCall()
            }
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: Style.space(4)

            Button {
              Layout.fillWidth: true
              text: "Transfer"
              selected: root.transferMode === "blind"
              fontSize: Style.font.caption
              onClicked: root.startTransferMode("blind")
            }

            Button {
              Layout.fillWidth: true
              text: "Att. Xfer"
              selected: root.transferMode === "attended"
              tooltipText: "Start attended transfer"
              fontSize: Style.font.caption
              onClicked: root.startTransferMode("attended")
            }

            Button {
              Layout.fillWidth: true
              text: root.conferenceActive ? "Conf: On" : "Conference"
              selected: root.conferenceActive
              enabled: root.activeCalls.length >= 2 || root.conferenceActive
              tooltipText: "Merge active calls into local conference"
              fontSize: Style.font.caption
              onClicked: root.startConference()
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
              text: root.isError ? "⚠" : "ℹ"
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              color: root.isError ? "#ef4444" : "#3b82f6"
              font.bold: true
            }

            Text {
              text: root.lastMessage
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              color: Color.foreground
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
          color: Style.controlFill(false, false, Color.foreground, Color.accent)
          border.width: 1
          border.color: Color.popups.border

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
              color: Color.foreground
              selectByMouse: true
              clip: true
              onTextChanged: root.dialNumber = text
              onAccepted: root.dial(root.dialNumber)

              Text {
                visible: numberInput.text === ""
                text: "Enter number or ext..."
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                color: Qt.darker(Color.foreground, 1.8)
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
              color: padMouse.pressed ? Style.pressedFillFor(Color.foreground, Color.accent)
                    : (padMouse.containsMouse ? Style.hoverFillFor(Color.foreground, Color.accent) : "transparent")
              border.width: 1
              border.color: Color.popups.border

              ColumnLayout {
                anchors.centerIn: parent
                spacing: 0

                Text {
                  text: modelData.digit
                  font.family: Style.font.family
                  font.pixelSize: Style.font.title
                  font.bold: true
                  color: Color.foreground
                  Layout.alignment: Qt.AlignHCenter
                }

                Text {
                  visible: modelData.sub !== ""
                  text: modelData.sub
                  font.family: Style.font.family
                  font.pixelSize: Style.space(9)
                  color: Qt.darker(Color.foreground, 1.6)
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
            height: Style.space(42)
            visible: !root.isInCall
            radius: Style.cornerRadius
            color: callMouse.pressed ? "#15803d" : (callMouse.containsMouse ? "#16a34a" : "#22c55e")

            RowLayout {
              anchors.centerIn: parent
              spacing: Style.space(8)

              Text {
                text: "󰏲"
                font.family: Style.font.family
                font.pixelSize: Style.font.title
                color: "white"
              }

              Text {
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
            height: Style.space(42)
            visible: root.isInCall
            radius: Style.cornerRadius
            color: endMouse.pressed ? "#b91c1c" : (endMouse.containsMouse ? "#dc2626" : "#ef4444")

            RowLayout {
              anchors.centerIn: parent
              spacing: Style.space(8)

              Text {
                text: "󰏲"
                font.family: Style.font.family
                font.pixelSize: Style.font.title
                color: "white"
              }

              Text {
                text: "End Call"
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
          visible: root.recentList.length > 0
          spacing: Style.space(4)

          Text {
            text: "Recent Calls"
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
            color: Qt.darker(Color.foreground, 1.5)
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
                color: recMouse.containsMouse ? Style.hoverFillFor(Color.foreground, Color.accent) : "transparent"
                border.width: 1
                border.color: Color.popups.border

                Text {
                  anchors.centerIn: parent
                  text: modelData.number
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  color: Color.foreground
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
