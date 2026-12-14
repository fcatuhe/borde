import QtQuick
import Quickshell.Io

Item {
  id: root

  readonly property string pluginDir:
    decodeURIComponent(Qt.resolvedUrl(".").toString())
      .replace(/^file:\/\//, "").replace(/\/$/, "")

  property var snapshot: null
  property double lastUpdateMs: 0
  property string lastError: ""

  property string configuredAnchor: "1.1.1.1"
  property bool configuredNotify: true

  function configure(anchor, notify) {
    var a = (anchor && String(anchor).trim()) ? String(anchor).trim() : "1.1.1.1"
    var n = notify !== false
    if (a === configuredAnchor && n === configuredNotify) return
    configuredAnchor = a
    configuredNotify = n
    sendConfig()
  }

  function sendConfig() {
    if (!netdProc.running) return
    netdProc.write("config " + JSON.stringify({
      anchor: configuredAnchor,
      notify: configuredNotify
    }) + "\n")
  }

  function runSpeedTest() {
    if (!netdProc.running) return
    netdProc.write("speedtest\n")
  }

  IpcHandler {
    target: "francois.net"

    function speedTest(): void {
      root.runSpeedTest()
    }
  }

  Process {
    id: netdProc
    running: true
    stdinEnabled: true
    command: [root.pluginDir + "/bin/netd"]
    stdout: SplitParser {
      splitMarker: "\n"
      onRead: function(line) {
        if (!line || line.length > 262144) return
        try {
          var parsed = JSON.parse(line)
          if (parsed && typeof parsed === "object") {
            root.snapshot = parsed
            root.lastUpdateMs = Date.now()
            root.lastError = ""
          }
        } catch (e) {}
      }
    }
    stderr: SplitParser {
      splitMarker: "\n"
      onRead: function(line) {
        if (line && line.trim() !== "") root.lastError = line.trim()
      }
    }
    onStarted: root.sendConfig()
    onExited: restartTimer.start()
  }

  Timer {
    id: restartTimer
    interval: 2000
    onTriggered: netdProc.running = true
  }
}
