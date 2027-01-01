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

  // SIP Account settings state
  property string accountExtension: ""
  property string accountUsername: ""
  property string accountServer: ""
  property string accountPort: "5060"
  property string accountTransport: "udp"
  property string accountStun: ""
  property string accountPassword: ""
  property bool accountHasPassword: false
  property string accountMessage: ""
  property bool accountIsError: false

  // Drawer states
  property bool showAudioSettings: false
  property bool showAccountSettings: false
  property bool showCodecSettings: false
  property bool showPbxSettings: false
  property bool showLogs: false
  property bool showRecents: false
  property bool showSpeedDial: false
  property bool speedDialPinned: false
  property string logOutput: "Loading logs..."
  property string lastMessage: ""
  property bool isError: false

  // Speed dial & BLF state
  property int speedDialRevision: 0
  property int speedDialMutationSeq: 0
  property string speedDialDomain: ""
  property bool speedDialBlfAvailable: false
  property string speedDialError: ""
  property bool speedDialEditing: false
  property string speedDialEditId: ""
  property string speedDialEditName: ""
  property string speedDialEditNumber: ""
  property bool speedDialEditWatch: false
  property bool speedDialEditingDomain: false
  property string speedDialDomainDraft: ""
  readonly property bool speedDialVisible: root.opened && root.showSpeedDial && !root.showAudioSettings && !root.showLogs && !root.showRecents
  readonly property real panelAvailableWidth: panel.fittedContentWidth(panel.contentWidth)
  readonly property bool speedDialSideBySide: root.showSpeedDial && root.speedDialPinned && !root.showAudioSettings && !root.showLogs && !root.showRecents && root.panelAvailableWidth >= Style.space(580)
  readonly property bool speedDialBusy: speedDialSaveProcess.running || speedDialDeleteProcess.running || speedDialMoveProcess.running || speedDialDomainProcess.running

  ListModel {
    id: speedDialModel
  }

  readonly property int speedDialPageSize: 7
  property int speedDialPage: 0
  readonly property int speedDialTotalPages: Math.max(1, Math.ceil(speedDialModel.count / root.speedDialPageSize))
  readonly property int speedDialPageStart: Math.min(root.speedDialPage, Math.max(0, root.speedDialTotalPages - 1)) * root.speedDialPageSize
  readonly property int speedDialPageWindowStart: {
    if (root.speedDialTotalPages <= 5) return 0
    return Math.max(0, Math.min(root.speedDialPage - 2, root.speedDialTotalPages - 5))
  }
  readonly property int speedDialPageWindowCount: Math.min(5, root.speedDialTotalPages)
  property int speedDialVersion: 0
  readonly property string speedDialQuery: (root.dialNumber || "").trim().toLowerCase()
  function speedDialMatches(name, number) {
    if (root.speedDialQuery === "") return true
    var q = root.speedDialQuery
    return String(name || "").toLowerCase().indexOf(q) !== -1 ||
           String(number || "").toLowerCase().indexOf(q) !== -1
  }
  readonly property int speedDialMatchCount: {
    void(root.speedDialVersion)
    if (root.speedDialQuery === "") return speedDialModel.count
    var n = 0
    for (var i = 0; i < speedDialModel.count; ++i) {
      var row = speedDialModel.get(i)
      if (root.speedDialMatches(row.name, row.number)) n++
    }
    return n
  }

  function speedDialStateLabel(state) {
    if (state === "free") return "Free"
    if (state === "ringing") return "Ringing"
    if (state === "busy") return "Busy"
    return "Unknown"
  }

  function speedDialStateColor(state) {
    if (state === "free") return "#22c55e"
    if (state === "ringing") return "#f59e0b"
    if (state === "busy") return "#ef4444"
    return Qt.darker(ShellTheme.Color.foreground, 1.5)
  }

  function isNumericExtension(value) {
    return /^[0-9]{1,16}$/.test((value || "").trim())
  }

  function syncSpeedDialModel(entries) {
    var keepIds = {}
    for (var k = 0; k < entries.length; ++k) {
      keepIds[entries[k].id] = true
    }
    for (var r = speedDialModel.count - 1; r >= 0; --r) {
      if (!keepIds[speedDialModel.get(r).entryId]) {
        speedDialModel.remove(r)
      }
    }
    for (var i = 0; i < entries.length; ++i) {
      var item = entries[i]
      var itemWatch = item.watch === true
      var itemState = item.state || ""
      var foundIdx = -1
      for (var j = i; j < speedDialModel.count; ++j) {
        if (speedDialModel.get(j).entryId === item.id) {
          foundIdx = j
          break
        }
      }
      if (foundIdx === -1) {
        speedDialModel.insert(i, {
          entryId: item.id,
          name: item.name,
          number: item.number,
          watch: itemWatch,
          state: itemState
        })
      } else {
        if (foundIdx !== i) {
          speedDialModel.move(foundIdx, i, 1)
        }
        var existing = speedDialModel.get(i)
        if (existing.name !== item.name) speedDialModel.setProperty(i, "name", item.name)
        if (existing.number !== item.number) speedDialModel.setProperty(i, "number", item.number)
        if (existing.watch !== itemWatch) speedDialModel.setProperty(i, "watch", itemWatch)
        if (existing.state !== itemState) speedDialModel.setProperty(i, "state", itemState)
      }
    }
    var maxPage = Math.max(0, Math.ceil(speedDialModel.count / root.speedDialPageSize) - 1)
    if (root.speedDialPage > maxPage) {
      root.speedDialPage = maxPage
    }
    root.speedDialVersion += 1
  }

  function clearStaleSpeedDialLamps() {
    root.speedDialBlfAvailable = false
    for (var i = 0; i < speedDialModel.count; ++i) {
      var row = speedDialModel.get(i)
      if (row.watch && row.state !== "unknown") {
        speedDialModel.setProperty(i, "state", "unknown")
      }
    }
  }

  function applySpeedDialPayload(data, clearError) {
    if (!data || !Array.isArray(data.entries)) return false
    root.speedDialRevision = typeof data.revision === "number" ? data.revision : 0
    root.speedDialDomain = data.domain || ""
    root.syncSpeedDialModel(data.entries)
    root.speedDialBlfAvailable = data.blfAvailable === true
    if (clearError) {
      root.speedDialError = ""
    }
    return true
  }

  function loadSpeedDial(explicitRetry) {
    if (!speedDialListProcess.running) {
      speedDialListProcess.pollSeq = root.speedDialMutationSeq
      speedDialListProcess.clearErrorOnLoad = explicitRetry === true
      speedDialListProcess.running = true
    }
  }

  function startAddSpeedDial() {
    root.speedDialEditing = true
    root.speedDialEditingDomain = false
    root.speedDialEditId = ""
    root.speedDialEditName = ""
    root.speedDialEditNumber = ""
    root.speedDialEditWatch = false
    root.speedDialError = ""
  }

  function startEditSpeedDial(entryId, name, number, watch) {
    root.speedDialEditing = true
    root.speedDialEditingDomain = false
    root.speedDialEditId = entryId || ""
    root.speedDialEditName = name || ""
    root.speedDialEditNumber = number || ""
    root.speedDialEditWatch = watch === true
    root.speedDialError = ""
  }

  function saveSpeedDialEntry() {
    if (root.speedDialBusy) return
    root.speedDialError = ""
    root.speedDialMutationSeq += 1
    var cmd = [
      root.dialerBin, "speed-dial", "save",
      "--name=" + root.speedDialEditName,
      "--number=" + root.speedDialEditNumber,
      root.speedDialEditWatch ? "--watch" : "--no-watch",
      "--expected-revision=" + String(root.speedDialRevision)
    ]
    if (root.speedDialEditId !== "") {
      cmd.push("--id=" + root.speedDialEditId)
    }
    speedDialSaveProcess.command = cmd
    speedDialSaveProcess.running = true
  }

  function deleteSpeedDialEntry(entryId) {
    if (root.speedDialBusy || !entryId) return
    root.speedDialError = ""
    root.speedDialMutationSeq += 1
    speedDialDeleteProcess.command = [
      root.dialerBin, "speed-dial", "delete",
      "--id=" + entryId,
      "--expected-revision=" + String(root.speedDialRevision)
    ]
    speedDialDeleteProcess.running = true
  }

  function moveSpeedDialEntry(entryId, direction) {
    if (root.speedDialBusy || !entryId) return
    if (direction !== "up" && direction !== "down") return
    root.speedDialError = ""
    root.speedDialMutationSeq += 1
    speedDialMoveProcess.movedEntryId = entryId
    speedDialMoveProcess.command = [
      root.dialerBin, "speed-dial", "move",
      "--id=" + entryId,
      "--direction=" + direction,
      "--expected-revision=" + String(root.speedDialRevision)
    ]
    speedDialMoveProcess.running = true
  }

  function saveSpeedDialDomain() {
    if (root.speedDialBusy) return
    root.speedDialError = ""
    root.speedDialMutationSeq += 1
    speedDialDomainProcess.command = [
      root.dialerBin, "speed-dial", "set-domain",
      "--domain=" + root.speedDialDomainDraft,
      "--expected-revision=" + String(root.speedDialRevision)
    ]
    speedDialDomainProcess.running = true
  }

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
    if (root.transferMode !== "" && !root.showSpeedDial) {
      root.showSpeedDial = true
      root.loadSpeedDial(false)
    }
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

  function loadAccount() {
    if (!accountProcess.running) {
      accountProcess.running = true
    }
  }

  function saveAccount() {
    if (accountSaveProcess.running) return
    accountMessage = ""
    accountIsError = false
    accountSaveProcess.pendingPassword = root.accountPassword
    accountSaveProcess.stdinEnabled = true
    accountSaveProcess.command = [
      root.dialerBin, "set-account",
      "--server", root.accountServer,
      "--extension", root.accountExtension,
      "--username", root.accountUsername,
      "--port", root.accountPort,
      "--transport", root.accountTransport,
      "--stun", root.accountStun,
      "--password-stdin"
    ]
    accountSaveProcess.running = true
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
    if (showAudioSettings) {
      if (showAccountSettings) loadAccount()
      else if (showCodecSettings) loadCodecs()
      else if (showPbxSettings) loadPbxCodes()
      else loadAudioDevices()
    }
    if (showLogs) loadLogs()
    if (showSpeedDial && !showAudioSettings && !showLogs) loadSpeedDial()
  }

  function close() {
    root.controller.hide()
    root.showAudioSettings = false
    root.showAccountSettings = false
    root.showCodecSettings = false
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

  function formatRecentTime(ts) {
    if (!ts) return ""
    var nowSec = Math.floor(Date.now() / 1000)
    var diff = Math.max(0, nowSec - Number(ts))
    if (diff < 60) return "Just now"
    if (diff < 3600) return Math.floor(diff / 60) + "m ago"
    if (diff < 86400) return Math.floor(diff / 3600) + "h ago"
    var d = new Date(Number(ts) * 1000)
    return d.toLocaleDateString(Qt.locale(), "MMM d")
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

  // Speed dial BLF poll timer (1s while visible, one request in flight)
  Timer {
    interval: 1000
    running: root.speedDialVisible
    repeat: true
    onTriggered: root.loadSpeedDial(false)
  }

  Process {
    id: speedDialListProcess
    property int pollSeq: 0
    property bool clearErrorOnLoad: false
    running: false
    command: [root.dialerBin, "speed-dial", "list"]
    stdout: StdioCollector {
      id: speedDialListOut
      waitForEnd: true
    }
    onExited: function(code) {
      if (speedDialListProcess.pollSeq !== root.speedDialMutationSeq) {
        return
      }
      if (code !== 0) {
        root.clearStaleSpeedDialLamps()
        try {
          var errData = JSON.parse(speedDialListOut.text)
          root.speedDialError = errData.error || "Could not load speed dial."
        } catch (e) {
          root.speedDialError = "Could not load speed dial."
        }
        return
      }
      try {
        var data = JSON.parse(speedDialListOut.text)
        if (!root.applySpeedDialPayload(data, speedDialListProcess.clearErrorOnLoad)) {
          root.clearStaleSpeedDialLamps()
          root.speedDialError = "Could not read speed dial entries."
        }
      } catch (e) {
        root.clearStaleSpeedDialLamps()
        root.speedDialError = "Could not read speed dial entries."
      }
    }
  }

  Process {
    id: speedDialSaveProcess
    running: false
    stdout: StdioCollector {
      id: speedDialSaveOut
      waitForEnd: true
    }
    onExited: function(code) {
      try {
        var data = JSON.parse(speedDialSaveOut.text)
        if (code === 0 && data.ok === true) {
          root.speedDialMutationSeq += 1
          root.applySpeedDialPayload(data, true)
          root.speedDialEditing = false
          root.loadSpeedDial(false)
        } else {
          root.speedDialError = data.error || "Could not save speed dial entry."
        }
      } catch (e) {
        root.speedDialError = "Could not save speed dial entry."
      }
    }
  }

  Process {
    id: speedDialDeleteProcess
    running: false
    stdout: StdioCollector {
      id: speedDialDeleteOut
      waitForEnd: true
    }
    onExited: function(code) {
      try {
        var data = JSON.parse(speedDialDeleteOut.text)
        if (code === 0 && data.ok === true) {
          root.speedDialMutationSeq += 1
          root.applySpeedDialPayload(data, true)
          root.loadSpeedDial(false)
        } else {
          root.speedDialError = data.error || "Could not delete speed dial entry."
        }
      } catch (e) {
        root.speedDialError = "Could not delete speed dial entry."
      }
    }
  }

  Process {
    id: speedDialMoveProcess
    property string movedEntryId: ""
    running: false
    stdout: StdioCollector {
      id: speedDialMoveOut
      waitForEnd: true
    }
    onExited: function(code) {
      try {
        var data = JSON.parse(speedDialMoveOut.text)
        if (code === 0 && data.ok === true) {
          root.speedDialMutationSeq += 1
          root.applySpeedDialPayload(data, true)
          if (root.speedDialQuery === "" && speedDialMoveProcess.movedEntryId !== "") {
            for (var i = 0; i < speedDialModel.count; ++i) {
              if (speedDialModel.get(i).entryId === speedDialMoveProcess.movedEntryId) {
                root.speedDialPage = Math.floor(i / root.speedDialPageSize)
                break
              }
            }
          }
          root.loadSpeedDial(false)
        } else {
          root.speedDialError = data.error || "Could not reorder speed dial entry."
        }
      } catch (e) {
        root.speedDialError = "Could not reorder speed dial entry."
      } finally {
        speedDialMoveProcess.movedEntryId = ""
      }
    }
  }

  Process {
    id: speedDialDomainProcess
    running: false
    stdout: StdioCollector {
      id: speedDialDomainOut
      waitForEnd: true
    }
    onExited: function(code) {
      try {
        var data = JSON.parse(speedDialDomainOut.text)
        if (code === 0 && data.ok === true) {
          root.speedDialMutationSeq += 1
          root.applySpeedDialPayload(data, true)
          root.speedDialEditingDomain = false
          root.loadSpeedDial(false)
        } else {
          root.speedDialError = data.error || "Could not update BLF domain."
        }
      } catch (e) {
        root.speedDialError = "Could not update BLF domain."
      }
    }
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
            root.recentList = list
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

  Process {
    id: pbxActionProcess
    running: false
    onExited: function() {
      root.refreshStatus()
    }
  }

  Process {
    id: accountProcess
    running: false
    command: [root.dialerBin, "account"]
    stdout: StdioCollector {
      id: accountOut
      waitForEnd: true
      onStreamFinished: function() {
        try {
          var data = JSON.parse(accountOut.text)
          if (data.ok) {
            root.accountExtension = data.extension || ""
            root.accountUsername = data.username || ""
            root.accountServer = data.server || ""
            root.accountPort = String(data.port || 5060)
            root.accountTransport = data.transport || "udp"
            root.accountStun = data.stun_server || ""
            root.accountHasPassword = data.has_password === true
          }
        } catch (e) {}
      }
    }
  }

  Process {
    id: accountSaveProcess
    property string pendingPassword: ""
    running: false
    stdinEnabled: true
    onStarted: {
      write(accountSaveProcess.pendingPassword + "\n")
      accountSaveProcess.pendingPassword = ""
      stdinEnabled = false
    }
    stdout: StdioCollector {
      id: accountSaveOut
      waitForEnd: true
      onStreamFinished: function() {
        accountSaveProcess.stdinEnabled = true
        try {
          var data = JSON.parse(accountSaveOut.text)
          root.accountMessage = data.ok ? (data.message || "Account saved.") : (data.error || "Could not save SIP account.")
          root.accountIsError = !data.ok
          if (data.saved) {
            root.accountPassword = ""
            root.loadAccount()
          }
        } catch (e) {
          root.accountMessage = "Could not save SIP account."
          root.accountIsError = true
        }
        root.refreshStatus()
      }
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
    focusTarget: settingsButton
    anchorItem: root.anchorItem
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: (root.showSpeedDial && root.speedDialPinned && !root.showAudioSettings && !root.showLogs && !root.showRecents) ? Style.space(620) : Style.space(340)
    contentHeight: root.isInCall ? Style.space(600) : Style.space(540)

    ColumnLayout {
      anchors.fill: parent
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
          Layout.minimumWidth: 0
          spacing: 1

          Text {
            Layout.fillWidth: true
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: "SIP Softphone"
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
            color: ShellTheme.Color.foreground
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: Style.space(4)

            Rectangle {
              width: 7
              height: 7
              radius: 4
              color: root.isInCall ? "#3b82f6" : (root.registered ? "#22c55e" : "#ef4444")
            }

            Text {
              Layout.fillWidth: true
              elide: Text.ElideRight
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
              root.showAccountSettings = false
              root.showCodecSettings = false
              root.showPbxSettings = false
              root.showRecents = false
              root.loadLogs()
            }
          }
        }

        // Settings Toggle Button
        Button {
          id: settingsButton
          focusable: true
          iconText: ""
          text: ""
          tooltipText: root.showAudioSettings ? "Show Dialpad" : "Settings"
          selected: root.showAudioSettings
          fontSize: Style.font.caption
          onClicked: {
            root.showAudioSettings = !root.showAudioSettings
            if (root.showAudioSettings) {
              root.showLogs = false
              root.showRecents = false
              root.showAccountSettings = false
              root.showCodecSettings = false
              root.showPbxSettings = false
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
            else if (root.showAudioSettings && root.showAccountSettings) root.loadAccount()
            else if (root.showAudioSettings && root.showCodecSettings) root.loadCodecs()
            else if (root.showAudioSettings && root.showPbxSettings) root.loadPbxCodes()
            else if (root.showAudioSettings) root.loadAudioDevices()
            else if (root.showRecents) root.loadRecents()
            else if (root.showSpeedDial) root.loadSpeedDial(true)
          }
        }
      }

      // MicroSIP-style top tab bar
      RowLayout {
        Layout.fillWidth: true
        visible: !root.showAudioSettings && !root.showLogs
        spacing: Style.space(4)

        Button {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          text: "Dialpad"
          tooltipText: "Show Dialpad"
          selected: !root.showRecents && (!root.showSpeedDial || root.speedDialSideBySide)
          fontSize: Style.font.caption
          onClicked: {
            root.showRecents = false
            if (!root.speedDialPinned) {
              root.showSpeedDial = false
            }
          }
        }

        Button {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          text: "Recents"
          tooltipText: "Show Recent Calls"
          selected: root.showRecents
          fontSize: Style.font.caption
          onClicked: {
            root.showRecents = true
            root.showSpeedDial = false
            root.loadRecents()
          }
        }

        Button {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          text: "Speed Dial"
          tooltipText: "Show Speed Dial & BLF"
          selected: root.showSpeedDial && !root.showRecents
          fontSize: Style.font.caption
          onClicked: {
            root.showRecents = false
            if (root.speedDialPinned) {
              root.showSpeedDial = !root.showSpeedDial
            } else {
              root.showSpeedDial = true
            }
            if (root.showSpeedDial) {
              root.loadSpeedDial(true)
            }
          }
        }
      }

      // Settings tab bar (visible inside Settings drawer)
      RowLayout {
        Layout.fillWidth: true
        visible: root.showAudioSettings
        spacing: Style.space(4)

        Button {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          text: "Account"
          tooltipText: "SIP Account Settings"
          selected: root.showAccountSettings
          fontSize: Style.font.caption
          onClicked: {
            root.showAccountSettings = true
            root.showCodecSettings = false
            root.showPbxSettings = false
            root.accountMessage = ""
            root.loadAccount()
          }
        }

        Button {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          text: "Audio"
          tooltipText: "Audio & Ringer Settings"
          selected: !root.showAccountSettings && !root.showCodecSettings && !root.showPbxSettings
          fontSize: Style.font.caption
          onClicked: {
            root.showAccountSettings = false
            root.showCodecSettings = false
            root.showPbxSettings = false
            root.loadAudioDevices()
          }
        }

        Button {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          text: "Codecs"
          tooltipText: "Codec Priority"
          selected: root.showCodecSettings
          fontSize: Style.font.caption
          onClicked: {
            root.showAccountSettings = false
            root.showCodecSettings = true
            root.showPbxSettings = false
            root.loadCodecs()
          }
        }

        Button {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          text: "PBX"
          tooltipText: "PBX Feature Codes"
          selected: root.showPbxSettings
          fontSize: Style.font.caption
          onClicked: {
            root.showAccountSettings = false
            root.showCodecSettings = false
            root.showPbxSettings = true
            root.pbxMessage = ""
            root.loadPbxCodes()
          }
        }
      }

      // ----------------------------------------------------
      // VIEW A0: SIP ACCOUNT SETTINGS TAB
      // ----------------------------------------------------
      ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.showAudioSettings && root.showAccountSettings
        spacing: Style.space(6)

        Text {
          textFormat: Text.PlainText
          text: "SIP Account"
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
          color: ShellTheme.Color.foreground
        }

        Flickable {
          id: accountFormFlick
          Layout.fillWidth: true
          Layout.fillHeight: true
          contentWidth: width
          contentHeight: accountFormGrid.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

          ColumnLayout {
            id: accountFormGrid
            width: accountFormFlick.width - Style.space(4)
            spacing: Style.space(6)

            GridLayout {
              Layout.fillWidth: true
              columns: 2
              rowSpacing: Style.space(6)
              columnSpacing: Style.space(8)

              Text { text: "Server"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
              Rectangle {
                Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
                color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
                TextInput {
                  anchors.fill: parent; anchors.margins: Style.space(4)
                  text: root.accountServer; font.family: Style.font.family; font.pixelSize: Style.font.caption
                  color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
                  onTextChanged: root.accountServer = text
                }
              }

              Text { text: "Extension"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
              Rectangle {
                Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
                color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
                TextInput {
                  anchors.fill: parent; anchors.margins: Style.space(4)
                  text: root.accountExtension; font.family: Style.font.family; font.pixelSize: Style.font.caption
                  color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
                  onTextChanged: root.accountExtension = text
                }
              }

              Text { text: "Username"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
              Rectangle {
                Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
                color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
                TextInput {
                  anchors.fill: parent; anchors.margins: Style.space(4)
                  text: root.accountUsername; font.family: Style.font.family; font.pixelSize: Style.font.caption
                  color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
                  onTextChanged: root.accountUsername = text
                }
              }

              Text { text: "Password"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
              Rectangle {
                Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
                color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
                TextInput {
                  id: accountPasswordInput
                  anchors.fill: parent; anchors.margins: Style.space(4)
                  echoMode: TextInput.Password
                  text: root.accountPassword; font.family: Style.font.family; font.pixelSize: Style.font.caption
                  color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
                  onTextChanged: root.accountPassword = text
                }
                Text {
                  anchors.fill: parent; anchors.margins: Style.space(4)
                  verticalAlignment: Text.AlignVCenter
                  visible: accountPasswordInput.text === "" && root.accountHasPassword
                  textFormat: Text.PlainText
                  text: "Leave blank to keep current"
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  color: Qt.darker(ShellTheme.Color.foreground, 1.8)
                }
              }

              Text { text: "Port"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
              Rectangle {
                Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
                color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
                TextInput {
                  anchors.fill: parent; anchors.margins: Style.space(4)
                  text: root.accountPort; font.family: Style.font.family; font.pixelSize: Style.font.caption
                  color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
                  onTextChanged: root.accountPort = text
                }
              }

              Text { text: "STUN"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
              Rectangle {
                Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
                color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
                TextInput {
                  id: accountStunInput
                  anchors.fill: parent; anchors.margins: Style.space(4)
                  text: root.accountStun; font.family: Style.font.family; font.pixelSize: Style.font.caption
                  color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
                  onTextChanged: root.accountStun = text
                }
                Text {
                  anchors.fill: parent; anchors.margins: Style.space(4)
                  verticalAlignment: Text.AlignVCenter
                  visible: accountStunInput.text === ""
                  textFormat: Text.PlainText
                  text: "Optional (host:port)"
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  color: Qt.darker(ShellTheme.Color.foreground, 1.8)
                }
              }
            }

            Dropdown {
              Layout.fillWidth: true
              Layout.minimumWidth: 0
              label: "Transport"
              value: root.accountTransport
              options: [
                {value: "udp", label: "UDP"},
                {value: "tcp", label: "TCP"},
                {value: "tls", label: "TLS"},
                {value: "wss", label: "WSS (Secure WebSocket)"}
              ]
              onChanged: function(tp) { root.accountTransport = tp }
            }

            Text {
              Layout.fillWidth: true
              visible: root.accountMessage !== ""
              textFormat: Text.PlainText
              text: root.accountMessage
              wrapMode: Text.Wrap
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              color: root.accountIsError ? ShellTheme.Color.warning : ShellTheme.Color.foreground
            }
          }
        }

        Button {
          Layout.fillWidth: true
          text: accountSaveProcess.running ? "Saving…" : "Save & Restart SIP"
          fontSize: Style.font.caption
          enabled: !accountSaveProcess.running && !root.isInCall
          onClicked: root.saveAccount()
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
      // VIEW A: AUDIO SETTINGS DRAWER (When showAudioSettings is true)
      // ----------------------------------------------------
      ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: root.showAudioSettings && !root.showAccountSettings && !root.showCodecSettings && !root.showPbxSettings
        spacing: Style.space(8)

        Text {
          textFormat: Text.PlainText
          text: "Audio Settings"
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
          color: ShellTheme.Color.foreground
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
          color: ShellTheme.Color.foreground
        }

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: "FusionPBX defaults shown. Leave any field blank to disable that code."
          wrapMode: Text.Wrap
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          color: Qt.darker(ShellTheme.Color.foreground, 1.5)
        }

        GridLayout {
          Layout.fillWidth: true
          columns: 2
          rowSpacing: Style.space(6)
          columnSpacing: Style.space(8)

          Text { text: "DND On"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxDndOn; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxDndOn = text
            }
          }

          Text { text: "DND Off"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxDndOff; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxDndOff = text
            }
          }

          Text { text: "Record DTMF"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxRecord; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxRecord = text
            }
          }

          Text { text: "Park Code"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxPark; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxPark = text
            }
          }

          Text { text: "Pickup Prefix"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxPickup; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
              onTextChanged: root.pbxPickup = text
            }
          }

          Text { text: "Voicemail"; font.family: Style.font.family; font.pixelSize: Style.font.caption; color: ShellTheme.Color.foreground }
          Rectangle {
            Layout.fillWidth: true; height: Style.space(28); radius: Style.cornerRadius
            color: "transparent"; border.width: 1; border.color: ShellTheme.Color.popups.border
            TextInput {
              anchors.fill: parent; anchors.margins: Style.space(4)
              text: root.pbxVoicemail; font.family: Style.font.family; font.pixelSize: Style.font.caption
              color: ShellTheme.Color.foreground; selectByMouse: true; clip: true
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
          color: ShellTheme.Color.foreground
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
          iconText: ""
          text: "Back to Dialpad"
          fontSize: Style.font.body
          onClicked: root.showAudioSettings = false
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
      // VIEW C: STANDARD DIALPAD, RECENTS, OR SPEED DIAL PANE
      // ----------------------------------------------------
      RowLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: !root.showAudioSettings && !root.showLogs
        spacing: Style.space(10)

      ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumWidth: 0
        Layout.preferredWidth: root.speedDialSideBySide ? Style.space(290) : -1
        visible: !root.showRecents && (!root.showSpeedDial || root.speedDialSideBySide)
        spacing: Style.space(8)

        // Active Call Banner (if in call)
        Rectangle {
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(36)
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
              color: ShellTheme.Color.foreground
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

              textFormat: Text.PlainText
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
                ? Style.hoverFillFor(ShellTheme.Color.foreground, ShellTheme.Color.accent)
                : "transparent"
              border.width: 1
              border.color: modelData.selected ? ShellTheme.Color.accent : ShellTheme.Color.popups.border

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
                  color: ShellTheme.Color.foreground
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
              color: ShellTheme.Color.foreground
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
              text: (root.transferMode === "attended" ? "Attended Xfer:" : "Transfer to:") + " type or click Speed Dial"
              font.family: Style.font.family
              font.pixelSize: Style.space(10)
              color: ShellTheme.Color.foreground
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

        // Call State / Error Notice Banner
        Rectangle {
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(34)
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
          Layout.preferredHeight: Style.space(42)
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
                text: "Number or search..."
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
              Layout.preferredHeight: Style.space(46)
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

        Item {
          Layout.fillHeight: true
        }

      }

      // Dedicated vertical Recents tab view
      ColumnLayout {
        id: recentsPane
        visible: root.showRecents
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumWidth: 0
        spacing: Style.space(6)

        Text {
          Layout.fillWidth: true
          visible: root.recentList.length === 0
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: "No recent calls yet."
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          color: Qt.darker(ShellTheme.Color.foreground, 1.6)
        }

        Flickable {
          id: recentsFlick
          Layout.fillWidth: true
          Layout.fillHeight: true
          clip: true
          contentWidth: width
          contentHeight: recentsCol.implicitHeight + Style.space(2)

          ColumnLayout {
            id: recentsCol
            width: recentsFlick.width
            spacing: Style.space(4)

            Repeater {
              model: root.recentList

              delegate: Rectangle {
                required property var modelData
                Layout.fillWidth: true
                implicitHeight: recRowLayout.implicitHeight + Style.space(10)
                radius: Style.cornerRadius
                color: recRowMouse.pressed
                  ? Style.pressedFillFor(ShellTheme.Color.foreground, ShellTheme.Color.accent)
                  : (recRowMouse.containsMouse
                      ? Style.hoverFillFor(ShellTheme.Color.foreground, ShellTheme.Color.accent)
                      : "transparent")
                border.width: 1
                border.color: ShellTheme.Color.popups.border

                RowLayout {
                  id: recRowLayout
                  anchors.fill: parent
                  anchors.margins: Style.space(6)
                  spacing: Style.space(8)

                  Text {
                    textFormat: Text.PlainText
                    text: "↗"
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                    color: ShellTheme.Color.accent
                  }

                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: modelData.number
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    font.bold: true
                    color: ShellTheme.Color.foreground
                    elide: Text.ElideRight
                  }

                  Text {
                    textFormat: Text.PlainText
                    text: root.formatRecentTime(modelData.timestamp)
                    font.family: Style.font.family
                    font.pixelSize: Style.space(10)
                    color: Qt.darker(ShellTheme.Color.foreground, 1.6)
                  }
                }

                MouseArea {
                  id: recRowMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: {
                    root.dialNumber = modelData.number
                    root.handleSpeedDialClick(modelData.number)
                  }
                }
              }
            }
          }
        }
      }

      // Vertical separator when side-by-side
      Rectangle {
        visible: root.speedDialSideBySide
        Layout.fillHeight: true
        Layout.preferredWidth: 1
        color: ShellTheme.Color.popups.border
      }

      // Speed Dial Pane (single-column tab by default, optional pinned sidecar for BLF)
      ColumnLayout {
        id: speedDialPane
        visible: root.showSpeedDial && !root.showRecents
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumWidth: 0
        Layout.preferredWidth: root.speedDialSideBySide ? Style.space(290) : -1
        spacing: Style.space(6)

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(4)

          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: "Speed Dial"
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
            color: ShellTheme.Color.foreground
            elide: Text.ElideRight
          }

          Button {
            iconText: "󰐃"
            text: ""
            tooltipText: root.speedDialPinned ? "Unpin sidecar" : "Pin beside dialpad"
            selected: root.speedDialPinned
            fontSize: Style.font.caption
            onClicked: root.speedDialPinned = !root.speedDialPinned
          }

          Button {
            text: "Domain"
            tooltipText: root.speedDialDomain ? ("BLF domain: " + root.speedDialDomain) : "Set BLF tenant domain"
            selected: root.speedDialEditingDomain
            fontSize: Style.font.caption
            onClicked: {
              root.speedDialEditingDomain = !root.speedDialEditingDomain
              root.speedDialEditing = false
              root.speedDialDomainDraft = root.speedDialDomain
              root.speedDialError = ""
            }
          }

          Button {
            text: "+ Add"
            tooltipText: "Add speed dial entry"
            selected: root.speedDialEditing && root.speedDialEditId === ""
            fontSize: Style.font.caption
            onClicked: root.startAddSpeedDial()
          }
        }

        // BLF status / domain summary line
        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: root.speedDialDomain
            ? ("BLF: " + root.speedDialDomain + (root.speedDialBlfAvailable ? " • Live" : " • Unavailable"))
            : "Set tenant domain to enable BLF"
          font.family: Style.font.family
          font.pixelSize: Style.space(10)
          color: Qt.darker(ShellTheme.Color.foreground, 1.5)
          elide: Text.ElideRight
        }

        // Inline search bar when dialpad is hidden (unpinned single-column tab)
        Rectangle {
          Layout.fillWidth: true
          visible: !root.speedDialSideBySide
          height: Style.space(28)
          radius: Style.cornerRadius
          color: "transparent"
          border.width: 1
          border.color: speedDialSearchInput.activeFocus ? ShellTheme.Color.accent : ShellTheme.Color.popups.border

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(8)
            anchors.rightMargin: Style.space(4)
            spacing: Style.space(4)

            Item {
              Layout.fillWidth: true
              Layout.fillHeight: true

              TextInput {
                id: speedDialSearchInput
                anchors.fill: parent
                verticalAlignment: TextInput.AlignVCenter
                text: root.dialNumber
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                color: ShellTheme.Color.foreground
                selectByMouse: true
                clip: true
                onTextChanged: {
                  if (root.dialNumber !== text) {
                    root.dialNumber = text
                  }
                }
              }

              Text {
                anchors.fill: parent
                verticalAlignment: Text.AlignVCenter
                visible: speedDialSearchInput.text === ""
                textFormat: Text.PlainText
                text: "Search name or number…"
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                color: Qt.darker(ShellTheme.Color.foreground, 1.7)
              }
            }

            Button {
              visible: root.dialNumber !== ""
              text: "×"
              tooltipText: "Clear search"
              fontSize: Style.space(10)
              onClicked: {
                root.dialNumber = ""
                speedDialSearchInput.forceActiveFocus()
              }
            }
          }
        }

        // Domain configuration form
        Rectangle {
          Layout.fillWidth: true
          visible: root.speedDialEditingDomain
          radius: Style.cornerRadius
          color: Style.controlFill(false, false, ShellTheme.Color.foreground, ShellTheme.Color.accent)
          border.width: 1
          border.color: ShellTheme.Color.popups.border
          implicitHeight: domainFormCol.implicitHeight + Style.space(12)

          ColumnLayout {
            id: domainFormCol
            anchors.fill: parent
            anchors.margins: Style.space(6)
            spacing: Style.space(4)

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: "BLF Tenant Domain"
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              font.bold: true
              color: ShellTheme.Color.foreground
            }

            Rectangle {
              Layout.fillWidth: true
              height: Style.space(28)
              radius: Style.cornerRadius
              color: "transparent"
              border.width: 1
              border.color: ShellTheme.Color.popups.border

              TextInput {
                anchors.fill: parent
                anchors.margins: Style.space(4)
                text: root.speedDialDomainDraft
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                color: ShellTheme.Color.foreground
                selectByMouse: true
                clip: true
                onTextChanged: root.speedDialDomainDraft = text
                onAccepted: root.saveSpeedDialDomain()
              }
            }

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: "Changing the domain clears existing watch opt-ins."
              wrapMode: Text.Wrap
              font.family: Style.font.family
              font.pixelSize: Style.space(9)
              color: Qt.darker(ShellTheme.Color.foreground, 1.5)
            }

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(4)

              Button {
                Layout.fillWidth: true
                text: "Save"
                fontSize: Style.font.caption
                enabled: !root.speedDialBusy
                onClicked: root.saveSpeedDialDomain()
              }

              Button {
                Layout.fillWidth: true
                text: "Cancel"
                fontSize: Style.font.caption
                onClicked: {
                  root.speedDialEditingDomain = false
                  root.speedDialError = ""
                }
              }
            }
          }
        }

        // Add / Edit entry form
        Rectangle {
          Layout.fillWidth: true
          visible: root.speedDialEditing
          radius: Style.cornerRadius
          color: Style.controlFill(false, false, ShellTheme.Color.foreground, ShellTheme.Color.accent)
          border.width: 1
          border.color: ShellTheme.Color.popups.border
          implicitHeight: entryFormCol.implicitHeight + Style.space(12)

          ColumnLayout {
            id: entryFormCol
            anchors.fill: parent
            anchors.margins: Style.space(6)
            spacing: Style.space(4)

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: root.speedDialEditId ? "Edit Entry" : "New Entry"
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              font.bold: true
              color: ShellTheme.Color.foreground
            }

            Rectangle {
              Layout.fillWidth: true
              height: Style.space(28)
              radius: Style.cornerRadius
              color: "transparent"
              border.width: 1
              border.color: ShellTheme.Color.popups.border

              TextInput {
                id: sdNameInput
                anchors.fill: parent
                anchors.margins: Style.space(4)
                text: root.speedDialEditName
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                color: ShellTheme.Color.foreground
                selectByMouse: true
                clip: true
                onTextChanged: root.speedDialEditName = text

                Text {
                  textFormat: Text.PlainText
                  visible: sdNameInput.text === ""
                  text: "Name (e.g. Reception)"
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  color: Qt.darker(ShellTheme.Color.foreground, 1.8)
                  anchors.verticalCenter: parent.verticalCenter
                }
              }
            }

            Rectangle {
              Layout.fillWidth: true
              height: Style.space(28)
              radius: Style.cornerRadius
              color: "transparent"
              border.width: 1
              border.color: ShellTheme.Color.popups.border

              TextInput {
                id: sdNumberInput
                anchors.fill: parent
                anchors.margins: Style.space(4)
                text: root.speedDialEditNumber
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                color: ShellTheme.Color.foreground
                selectByMouse: true
                clip: true
                onTextChanged: {
                  root.speedDialEditNumber = text
                  if (!root.isNumericExtension(text)) {
                    root.speedDialEditWatch = false
                  }
                }
                onAccepted: root.saveSpeedDialEntry()

                Text {
                  textFormat: Text.PlainText
                  visible: sdNumberInput.text === ""
                  text: "Extension or number"
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  color: Qt.darker(ShellTheme.Color.foreground, 1.8)
                  anchors.verticalCenter: parent.verticalCenter
                }
              }
            }

            Button {
              Layout.fillWidth: true
              text: root.speedDialEditWatch ? "BLF Watch: On" : "BLF Watch: Off"
              selected: root.speedDialEditWatch
              enabled: root.speedDialDomain !== "" && root.isNumericExtension(root.speedDialEditNumber)
              fontSize: Style.font.caption
              onClicked: root.speedDialEditWatch = !root.speedDialEditWatch
            }

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(4)

              Button {
                Layout.fillWidth: true
                text: "Save"
                fontSize: Style.font.caption
                enabled: !root.speedDialBusy
                onClicked: root.saveSpeedDialEntry()
              }

              Button {
                Layout.fillWidth: true
                text: "Cancel"
                fontSize: Style.font.caption
                onClicked: {
                  root.speedDialEditing = false
                  root.speedDialError = ""
                }
              }
            }
          }
        }

        // Speed dial error notice
        RowLayout {
          Layout.fillWidth: true
          visible: root.speedDialError !== ""
          spacing: Style.space(4)

          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: root.speedDialError
            wrapMode: Text.Wrap
            font.family: Style.font.family
            font.pixelSize: Style.space(10)
            color: ShellTheme.Color.warning
          }

          Button {
            text: "✕"
            tooltipText: "Dismiss error"
            fontSize: Style.space(9)
            onClicked: root.speedDialError = ""
          }
        }

        // Scrollable speed dial list
        Flickable {
          id: speedDialFlick
          Layout.fillWidth: true
          Layout.fillHeight: true
          contentWidth: width
          contentHeight: speedDialRows.implicitHeight + Style.space(2)
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          flickableDirection: Flickable.VerticalFlick
          ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

          ColumnLayout {
            id: speedDialRows
            width: speedDialFlick.width
            spacing: Style.space(4)

            Text {
              Layout.fillWidth: true
              visible: (speedDialModel.count === 0 || (root.speedDialQuery !== "" && root.speedDialMatchCount === 0)) && !root.speedDialEditing
              textFormat: Text.PlainText
              text: speedDialModel.count === 0
                ? "No speed dial entries yet. Click + Add to save a number."
                : ("No speed dials matching \"" + root.dialNumber.trim() + "\".")
              wrapMode: Text.Wrap
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              color: Qt.darker(ShellTheme.Color.foreground, 1.6)
            }

            Repeater {
              model: speedDialModel

              Rectangle {
                id: sdRow
                required property int index
                required property string entryId
                required property string name
                required property string number
                required property bool watch
                required property string state
                visible: root.speedDialQuery !== ""
                  ? root.speedDialMatches(sdRow.name, sdRow.number)
                  : (sdRow.index >= root.speedDialPageStart && sdRow.index < root.speedDialPageStart + root.speedDialPageSize)
                Layout.fillWidth: true
                implicitHeight: sdRowLayout.implicitHeight + Style.space(10)
                radius: Style.cornerRadius
                color: sdRowMouse.pressed
                  ? Style.pressedFillFor(ShellTheme.Color.foreground, ShellTheme.Color.accent)
                  : (sdRowMouse.containsMouse || sdDialTarget.activeFocus
                      ? Style.hoverFillFor(ShellTheme.Color.foreground, ShellTheme.Color.accent)
                      : "transparent")
                border.width: 1
                border.color: sdDialTarget.activeFocus ? ShellTheme.Color.accent : ShellTheme.Color.popups.border

                RowLayout {
                  id: sdRowLayout
                  anchors.fill: parent
                  anchors.margins: Style.space(5)
                  spacing: Style.space(4)

                  Item {
                    id: sdDialTarget
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    implicitHeight: sdInfoCol.implicitHeight
                    activeFocusOnTab: true
                    Keys.onReturnPressed: root.handleSpeedDialClick(sdRow.number)
                    Keys.onEnterPressed: root.handleSpeedDialClick(sdRow.number)
                    Keys.onSpacePressed: root.handleSpeedDialClick(sdRow.number)

                    ColumnLayout {
                      id: sdInfoCol
                      anchors.fill: parent
                      spacing: 1

                      Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: sdRow.name
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        color: ShellTheme.Color.foreground
                        elide: Text.ElideRight
                      }

                      RowLayout {
                        Layout.fillWidth: true
                        spacing: Style.space(5)

                        Text {
                          Layout.fillWidth: true
                          textFormat: Text.PlainText
                          text: sdRow.number
                          font.family: Style.font.family
                          font.pixelSize: Style.space(10)
                          color: Qt.darker(ShellTheme.Color.foreground, 1.5)
                          elide: Text.ElideRight
                        }

                        RowLayout {
                          visible: sdRow.watch === true
                          spacing: Style.space(3)

                          Rectangle {
                            width: 7
                            height: 7
                            radius: 4
                            color: root.speedDialStateColor(sdRow.state)
                          }

                          Text {
                            textFormat: Text.PlainText
                            text: root.speedDialStateLabel(sdRow.state)
                            font.family: Style.font.family
                            font.pixelSize: Style.space(10)
                            color: root.speedDialStateColor(sdRow.state)
                          }
                        }
                      }
                    }

                    MouseArea {
                      id: sdRowMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.handleSpeedDialClick(sdRow.number)
                    }
                  }

                  Button {
                    text: "▲"
                    tooltipText: "Move entry up"
                    fontSize: Style.space(10)
                    enabled: !root.speedDialBusy && root.speedDialQuery === "" && sdRow.index > 0
                    onClicked: root.moveSpeedDialEntry(sdRow.entryId, "up")
                  }

                  Button {
                    text: "▼"
                    tooltipText: "Move entry down"
                    fontSize: Style.space(10)
                    enabled: !root.speedDialBusy && root.speedDialQuery === "" && sdRow.index < speedDialModel.count - 1
                    onClicked: root.moveSpeedDialEntry(sdRow.entryId, "down")
                  }

                  Button {
                    text: "Edit"
                    tooltipText: "Edit speed dial entry"
                    fontSize: Style.space(10)
                    enabled: !root.speedDialBusy
                    onClicked: root.startEditSpeedDial(sdRow.entryId, sdRow.name, sdRow.number, sdRow.watch)
                  }

                  Button {
                    text: "Del"
                    tooltipText: "Delete speed dial entry"
                    fontSize: Style.space(10)
                    enabled: !root.speedDialBusy
                    onClicked: root.deleteSpeedDialEntry(sdRow.entryId)
                  }
                }
              }
            }
          }
        }

        // Pagination bar (up to 5 page numbers visible on the bottom row)
        RowLayout {
          Layout.fillWidth: true
          Layout.topMargin: Style.space(2)
          visible: root.speedDialQuery === "" && root.speedDialTotalPages > 1
          spacing: Style.space(4)

          Item { Layout.fillWidth: true }

          Button {
            text: "‹"
            tooltipText: "Previous page"
            fontSize: Style.space(10)
            enabled: root.speedDialPage > 0
            onClicked: {
              root.speedDialPage = Math.max(0, root.speedDialPage - 1)
              speedDialFlick.contentY = 0
            }
          }

          Repeater {
            model: root.speedDialPageWindowCount

            Button {
              required property int index
              readonly property int pageIdx: root.speedDialPageWindowStart + index
              text: String(pageIdx + 1)
              tooltipText: "Page " + (pageIdx + 1)
              fontSize: Style.space(10)
              selected: pageIdx === root.speedDialPage
              onClicked: {
                root.speedDialPage = pageIdx
                speedDialFlick.contentY = 0
              }
            }
          }

          Button {
            text: "›"
            tooltipText: "Next page"
            fontSize: Style.space(10)
            enabled: root.speedDialPage < root.speedDialTotalPages - 1
            onClicked: {
              root.speedDialPage = Math.min(root.speedDialTotalPages - 1, root.speedDialPage + 1)
              speedDialFlick.contentY = 0
            }
          }

          Item { Layout.fillWidth: true }
        }
      }
      }
    }
  }
}
