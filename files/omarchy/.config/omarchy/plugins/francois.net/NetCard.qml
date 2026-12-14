import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Column {
  id: card

  property var snapshot: null
  property bool showSpeedButton: true
  property var strings: null
  signal speedTestRequested()

  spacing: Style.space(14)

  readonly property var link: snapshot && snapshot.link ? snapshot.link : null
  readonly property var stats: snapshot && snapshot.stats ? snapshot.stats : null
  readonly property var throughput: snapshot && snapshot.throughput ? snapshot.throughput : null
  readonly property var speed: snapshot && snapshot.speed ? snapshot.speed : null
  readonly property var history: snapshot && snapshot.history ? snapshot.history : []
  readonly property var liveBars: snapshot && snapshot.live_bars ? snapshot.live_bars : []
  readonly property var drops: snapshot && snapshot.drops ? snapshot.drops : []
  readonly property string netState: snapshot && snapshot.net_state ? snapshot.net_state : "starting"
  readonly property string severity: snapshot && snapshot.severity ? snapshot.severity : "good"
  readonly property bool isWifi: link && link.kind === "wifi"
  readonly property bool hasVpn: !!(link && link.vpn_iface)
  readonly property bool isMetered: !!(link && link.metered)
  readonly property bool isHotspot: !!(link && link.hotspot)
  readonly property bool isCaptive: !!(link && link.captive)
  readonly property string proxyHost: link && link.proxy ? link.proxy : ""

  readonly property color fg: Commons.Color.popups.text
  // Derived from theme popup text at 72% alpha so secondary labels follow the theme
  // while staying legible (theme color8 / muted can be very dark on dark palettes).
  readonly property color dim: Qt.rgba(fg.r, fg.g, fg.b, 0.72)
  readonly property color surface: Qt.rgba(fg.r, fg.g, fg.b, 0.05)
  readonly property color hairline: Qt.rgba(fg.r, fg.g, fg.b, 0.14)
  // Strict semantic palette:
  //   Health / quality ONLY: green (good), amber (warn), red (bad/down/loss)
  //   Traffic directions ONLY: purple (↑ up), sky blue (↓ down) — never collide with health
  readonly property color okTone: "#8bd46e"
  readonly property color warnTone: "#e6b450"
  readonly property color highWarnTone: "#f28f52"
  readonly property color errTone: Commons.Color.urgent
  readonly property color upTone: "#bb9af7"
  readonly property color downTone: "#6cb6ff"
  readonly property color wanLineTone: fg
  readonly property color localLineTone: Qt.rgba(fg.r, fg.g, fg.b, 0.45)
  readonly property color infoTone: Qt.rgba(fg.r, fg.g, fg.b, 0.78)

  // Speedometer dial and alert color share the exact same severity mapping
  readonly property string stateGlyph: {
    if (netState === "captive") return "󰦝"
    if (netState === "offline-local") return "󱚵"
    if (netState === "offline-wan" || netState === "no-link") return "󰲛"
    if (severity === "bad") return "󰾆"
    if (severity === "warn") return "󰾅"
    return "󰓅"
  }

  readonly property color stateTone: {
    if (netState === "starting") return dim
    if (severity === "down" || severity === "bad") return errTone
    if (severity === "warn") return warnTone
    return okTone
  }

  readonly property color localTone: {
    if (!stats || netState === "no-link") return dim
    if (netState === "offline-local") return errTone
    if (stats.gw_quiet) return dim
    if ((stats.local_lost >= 5 && stats.local_loss_pct >= 8) || (stats.local_ms !== null && stats.local_ms >= 60)) return errTone
    if ((stats.local_lost >= 2 && stats.local_loss_pct >= 3) || (stats.local_ms !== null && stats.local_ms >= 25)) return warnTone
    return okTone
  }

  readonly property color internetTone: {
    if (!stats || netState === "no-link") return dim
    if (netState === "offline-wan" || netState === "offline-local") return errTone
    if ((stats.lost >= 5 && stats.loss_pct >= 8) || (stats.total_ms !== null && stats.total_ms >= 180)) return errTone
    if (isCaptive || (stats.lost >= 2 && stats.loss_pct >= 3) || (stats.total_ms !== null && stats.total_ms >= 80)) return warnTone
    return okTone
  }

  function t(key) {
    return strings ? strings.t(key) : key
  }

  function fmtMs(v) {
    if (v === null || v === undefined) return "—"
    return (v >= 100 ? Math.round(v) : v.toFixed(1)) + "ms"
  }

  // Uniform bytes/sec everywhere: integer KB/s up to 999, always 0.0 MB/s at >= 1 MB/s.
  function fmtRate(bytesPerSec) {
    if (!bytesPerSec || bytesPerSec <= 0) return "0 KB/s"
    var kb = Math.round(bytesPerSec / 1000)
    if (kb <= 999) return kb + " KB/s"
    return (bytesPerSec / 1000000).toFixed(1) + " MB/s"
  }

  function fmtRateFromMbps(mbps) {
    if (mbps === null || mbps === undefined) return "—"
    return fmtRate(mbps * 125000)
  }

  function fmtDur(s) {
    s = Math.max(0, Math.round(s || 0))
    if (s < 60) return s + "s"
    var m = Math.floor(s / 60)
    var r = s % 60
    return r > 0 ? m + "m " + r + "s" : m + "m"
  }

  function fmtClock(ts) {
    if (!ts) return ""
    var d = new Date(ts * 1000)
    return String(d.getHours()).padStart(2, "0") + ":" + String(d.getMinutes()).padStart(2, "0")
  }

  function statusLabel() {
    switch (netState) {
      case "online": return t("status.online")
      case "degraded-local": return t("status.wifiLag")
      case "degraded-wan": return t("status.ispLoss")
      case "captive": return t("status.captive")
      case "offline-local": return t("status.routerDown")
      case "offline-wan": return t("status.ispDown")
      case "no-link": return t("status.noLink")
      default: return t("status.starting")
    }
  }

  // Physical Wi-Fi RSSI scale: -90 dBm (unusable, 0%) to -30 dBm (max, 100%).
  function signalQuality(dbm) {
    var pct = Math.max(0.05, Math.min(1.0, (dbm + 90) / 60.0))
    if (dbm >= -67) return { tone: okTone, pct: pct }
    if (dbm >= -75) return { tone: warnTone, pct: pct }
    return { tone: errTone, pct: pct }
  }

  // 4-step severity meter (1..4 pips: more lit pips = worse; all lit pips take the current level color)
  function retriesQuality(pct) {
    if (pct < 5) return { tone: okTone, pips: 1 }
    if (pct < 10) return { tone: warnTone, pips: 2 }
    if (pct <= 20) return { tone: highWarnTone, pips: 3 }
    return { tone: errTone, pips: 4 }
  }

  function jitterQuality(ms) {
    if (ms < 10) return { tone: okTone, pips: 1 }
    if (ms < 20) return { tone: warnTone, pips: 2 }
    if (ms <= 40) return { tone: highWarnTone, pips: 3 }
    return { tone: errTone, pips: 4 }
  }

  function hardwareLine() {
    if (!link || link.kind === "none") return ""
    var parts = []
    if (link.iface) parts.push(link.iface)
    if (link.band) parts.push(link.band)
    if (link.channel) parts.push("Ch " + link.channel)
    if (link.rate_mbps) parts.push(fmtRateFromMbps(link.rate_mbps) + " link")
    return parts.join(" · ")
  }

  onSnapshotChanged: if (chartCanvas.visible) chartCanvas.requestPaint()

  // ---- 1. Header -----------------------------------------------------------
  Row {
    width: parent.width
    spacing: Style.space(10)

    Text {
      textFormat: Text.PlainText
      text: card.stateGlyph
      color: card.stateTone
      font.family: Style.font.family
      font.pixelSize: Style.fontPx(1.8)
      anchors.verticalCenter: parent.verticalCenter
    }

    Text {
      textFormat: Text.PlainText
      text: card.isWifi
        ? (card.link.ssid || card.link.iface)
        : (card.link && card.link.kind === "wired" ? card.t("wired.label") : card.t("bar.offline"))
      color: card.fg
      font.family: Style.font.family
      font.pixelSize: Style.font.heading
      font.bold: true
      elide: Text.ElideRight
      width: parent.width - statusBadge.width - Style.space(42)
      anchors.verticalCenter: parent.verticalCenter
    }

    Rectangle {
      id: statusBadge
      width: statusTxt.implicitWidth + Style.space(16)
      height: statusTxt.implicitHeight + Style.space(8)
      radius: Style.space(3)
      color: Qt.rgba(card.stateTone.r, card.stateTone.g, card.stateTone.b, 0.14)
      border.color: Qt.rgba(card.stateTone.r, card.stateTone.g, card.stateTone.b, 0.45)
      border.width: 1
      anchors.verticalCenter: parent.verticalCenter

      Text {
        id: statusTxt
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: card.statusLabel()
        color: card.stateTone
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        font.bold: true
      }
    }
  }

  Rectangle { width: parent.width; height: 1; color: card.hairline }

  // Fixed cell widths measured in the active font so live numbers never jitter horizontally.
  TextMetrics {
    id: latCellMetrics
    font.family: Style.font.family
    font.pixelSize: Style.font.heading
    font.bold: true
    text: "999ms"
  }

  TextMetrics {
    id: rateCellMetrics
    font.family: Style.font.family
    font.pixelSize: Style.font.heading
    font.bold: true
    text: "999 KB/s"
  }

  TextMetrics {
    id: btnCellMetrics
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    text: "↻ Testing…"
  }

  // ---- 2. Raw Latency + Down + Up (fixed right-aligned cells) + Test -------
  Item {
    width: parent.width
    height: Math.max(latCol.implicitHeight, downCol.implicitHeight, upCol.implicitHeight, speedBtn.visible ? speedBtn.implicitHeight : 0)

    // Latency (fixed-width right-aligned cell)
    Column {
      id: latCol
      width: Math.max(Math.ceil(latCellMetrics.advanceWidth), latLbl.implicitWidth)
      spacing: Style.space(2)
      anchors.verticalCenter: parent.verticalCenter

      Text {
        id: latLbl
        width: parent.width
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: card.t("hero.latency")
        color: card.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Text {
        width: parent.width
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: card.stats && card.stats.total_ms !== null
          ? Math.round(card.stats.total_ms) + "ms"
          : "—"
        color: card.stateTone
        font.family: Style.font.family
        font.pixelSize: Style.font.heading
        font.bold: true
      }

      Text {
        visible: !!(card.stats && card.stats.lost > 0)
        width: parent.width
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: card.stats ? card.stats.lost + " lost" : ""
        color: card.stats && card.stats.lost >= 5 ? card.errTone
          : (card.stats && card.stats.lost >= 2 ? card.warnTone : card.dim)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        font.bold: !!(card.stats && card.stats.lost >= 2)
      }
    }

    // Upload (order matches graph: ↑ UP then ↓ DOWN; arrow lives in header so value never jitters)
    Column {
      id: upCol
      width: Math.ceil(rateCellMetrics.advanceWidth)
      anchors.left: latCol.right
      anchors.leftMargin: Style.space(22)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      Text {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: card.t("hero.up")
        color: card.upTone
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        font.bold: true
      }

      Text {
        width: parent.width
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: card.fmtRate(card.throughput ? card.throughput.tx_bps : 0)
        color: card.upTone
        font.family: Style.font.family
        font.pixelSize: Style.font.heading
        font.bold: true
      }
    }

    // Download
    Column {
      id: downCol
      width: Math.ceil(rateCellMetrics.advanceWidth)
      anchors.left: upCol.right
      anchors.leftMargin: Style.space(18)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      Text {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: card.t("hero.down")
        color: card.downTone
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        font.bold: true
      }

      Text {
        width: parent.width
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: card.fmtRate(card.throughput ? card.throughput.rx_bps : 0)
        color: card.downTone
        font.family: Style.font.family
        font.pixelSize: Style.font.heading
        font.bold: true
      }
    }

    // Right: Fixed-width Speed Test button
    Rectangle {
      id: speedBtn
      visible: card.showSpeedButton
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      implicitWidth: Math.ceil(btnCellMetrics.advanceWidth) + Style.space(16)
      implicitHeight: speedBtnTxt.implicitHeight + Style.space(10)
      radius: Style.space(3)
      color: speedMouse.containsMouse ? Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.14) : card.surface
      border.color: card.isMetered ? Qt.rgba(card.warnTone.r, card.warnTone.g, card.warnTone.b, 0.5) : card.hairline
      border.width: 1
      opacity: (card.speed && card.speed.running) || card.netState.indexOf("offline") === 0 || card.netState === "no-link" ? 0.5 : 1.0

      Text {
        id: speedBtnTxt
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: card.speed && card.speed.running
          ? card.t("speed.running")
          : (card.speed && card.speed.down_mbps !== null
              ? "↻ " + card.t("speed.again")
              : "⚡ " + (card.isMetered ? card.t("speed.metered") : card.t("speed.button")))
        color: card.isMetered ? card.warnTone : card.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }

      MouseArea {
        id: speedMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        enabled: !(card.speed && card.speed.running) && card.netState.indexOf("offline") !== 0 && card.netState !== "no-link"
        onClicked: card.speedTestRequested()
      }
    }
  }

  // Inline Speed Burst result (right above the diagram when run)
  Rectangle {
    visible: !!(card.speed && (card.speed.running || card.speed.down_mbps !== null || card.speed.error))
    width: parent.width
    height: spdCol.implicitHeight + Style.space(14)
    radius: Style.space(3)
    color: card.surface
    border.color: card.hairline
    border.width: 1

    Column {
      id: spdCol
      anchors.fill: parent
      anchors.margins: Style.space(7)
      spacing: Style.space(4)

      Item {
        width: parent.width
        height: spdHead.implicitHeight
        Text {
          id: spdHead
          textFormat: Text.PlainText
          text: card.speed && card.speed.running ? card.t("speed.running") : card.t("speed.header")
          color: card.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
        Text {
          anchors.right: parent.right
          textFormat: Text.PlainText
          text: card.speed && card.speed.bytes_used > 0
            ? card.t("speed.used").arg((card.speed.bytes_used / (1024 * 1024)).toFixed(1))
            : ""
          color: card.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      Text {
        visible: !!(card.speed && card.speed.error)
        textFormat: Text.PlainText
        text: card.speed && card.speed.error ? card.speed.error : ""
        color: card.errTone
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }

      Item {
        visible: !!(card.speed && card.speed.down_mbps !== null)
        width: parent.width
        height: spdDown.implicitHeight

        Row {
          spacing: Style.space(14)
          Text {
            id: spdUp
            visible: !!(card.speed && card.speed.up_mbps !== null)
            textFormat: Text.PlainText
            text: "↑ " + (card.speed ? card.fmtRateFromMbps(card.speed.up_mbps) : "—")
            color: card.upTone
            font.family: Style.font.family
            font.pixelSize: Style.font.title
            font.bold: true
          }
          Text {
            id: spdDown
            textFormat: Text.PlainText
            text: "↓ " + (card.speed ? card.fmtRateFromMbps(card.speed.down_mbps) : "—")
            color: card.downTone
            font.family: Style.font.family
            font.pixelSize: Style.font.title
            font.bold: true
          }
        }

        Text {
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          visible: !!(card.speed && card.speed.loaded_delta_ms !== null)
          textFormat: Text.PlainText
          text: card.speed && card.speed.loaded_delta_ms !== null
            ? card.t("speed.loaded").arg(Math.round(card.speed.loaded_delta_ms))
            : ""
          color: card.speed && card.speed.loaded_delta_ms >= 30 ? card.warnTone : card.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }
      }
    }
  }

  // ---- 3. Split-Scale Diagram: 10m (60×10s bars) | 20s LIVE (20×1s bars) ---
  Column {
    width: parent.width
    spacing: Style.space(6)

    Item {
      width: parent.width
      height: chartTitleTxt.implicitHeight

      Text {
        id: chartTitleTxt
        textFormat: Text.PlainText
        text: card.t("chart.title")
        color: card.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Row {
        anchors.right: parent.right
        spacing: Style.space(10)
        Text {
          textFormat: Text.PlainText
          text: "━ " + card.t("chart.wan")
          color: card.wanLineTone
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
        Text {
          textFormat: Text.PlainText
          text: "━ " + card.t("chart.local")
          color: card.localLineTone
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
        Text {
          textFormat: Text.PlainText
          text: "│ " + card.t("chart.loss")
          color: card.errTone
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }
    }

    Rectangle {
      width: parent.width
      height: Style.space(164)
      radius: Style.space(3)
      color: Qt.rgba(0, 0, 0, 0.22)
      border.color: card.hairline
      border.width: 1

      Canvas {
        id: chartCanvas
        anchors.fill: parent
        anchors.margins: Style.space(6)
        onVisibleChanged: if (visible) requestPaint()

        onPaint: {
          var ctx = getContext("2d")
          ctx.clearRect(0, 0, width, height)

          var hist = card.history || []
          var live = card.liveBars || []
          if (hist.length === 0 && live.length === 0) return

          // 120 fixed slots total (exact 50/50 center split, identical bar width):
          //   Slots 0..59   (left 50%):  10 min history @ 10 s per bar
          //   Slots 60..119 (right 50%): last 60 s live @ 1 s per bar
          var histSlots = 60
          var liveSlots = 60
          var totalSlots = histSlots + liveSlots
          var gapZone = 4
          var stepX = (width - gapZone) / totalSlots
          var barW = Math.max(1.8, stepX - 0.9)
          var splitX = histSlots * stepX + gapZone / 2

          // 3 equal vertical visual bands:
          //   Top 1/3:    Latency (linear, matches one traffic direction)
          //   Middle 1/3: Download speed bars growing UP (sqrt)
          //   Bottom 1/3: Upload speed bars growing DOWN (sqrt)
          var latTop = 2
          var latH = Math.floor(height * 0.32)
          var latBottom = latTop + latH
          var sepY = latBottom + 5
          var volTop = sepY + 4
          var volH = Math.max(20, height - volTop - 2)
          var volMid = volTop + volH / 2
          var halfVolH = volH / 2 - 2

          // Build ordered (x, tuple) list for unified ceiling & drawing
          var entries = []
          var hn = Math.min(hist.length, histSlots)
          var hStart = hist.length - hn
          for (var hi = 0; hi < hn; hi++) {
            var slotH = histSlots - hn + hi
            entries.push({ x: slotH * stepX + stepX / 2, pt: hist[hStart + hi] })
          }
          var ln = Math.min(live.length, liveSlots)
          var lStart = live.length - ln
          for (var li = 0; li < ln; li++) {
            var slotL = liveSlots - ln + li
            entries.push({ x: histSlots * stepX + gapZone + slotL * stepX + stepX / 2, pt: live[lStart + li] })
          }

          var maxLat = 30
          var maxRate = 250000 // 250 KB/s floor
          for (var i = 0; i < entries.length; i++) {
            var p = entries[i].pt
            var tot = (p[0] || 0) + (p[1] || 0)
            if (tot > maxLat) maxLat = tot
            var rx = p.length > 3 ? (p[3] || 0) : 0
            var tx = p.length > 4 ? (p[4] || 0) : 0
            if (rx > maxRate) maxRate = rx
            if (tx > maxRate) maxRate = tx
          }
          maxLat = Math.ceil(maxLat / 10) * 10

          // Subtle background highlight for the live 20s zone
          ctx.fillStyle = Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.03)
          ctx.fillRect(splitX, 0, width - splitX, height)

          // Vertical split line between 10m history and 20s live
          ctx.strokeStyle = Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.22)
          ctx.lineWidth = 1
          ctx.setLineDash([2, 3])
          ctx.beginPath()
          ctx.moveTo(splitX, 0)
          ctx.lineTo(splitX, height)
          ctx.stroke()
          ctx.setLineDash([])

          // Subtle mid-guide in latency band
          ctx.strokeStyle = Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.07)
          ctx.beginPath()
          ctx.moveTo(0, latTop + latH * 0.5)
          ctx.lineTo(width, latTop + latH * 0.5)
          ctx.stroke()

          // Divider between latency and speed bands
          ctx.strokeStyle = Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.16)
          ctx.beginPath()
          ctx.moveTo(0, sepY)
          ctx.lineTo(width, sepY)
          ctx.stroke()

          // Dashed butterfly center line
          ctx.strokeStyle = Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.18)
          ctx.setLineDash([2, 3])
          ctx.beginPath()
          ctx.moveTo(0, volMid)
          ctx.lineTo(width, volMid)
          ctx.stroke()
          ctx.setLineDash([])

          // Red loss ticks
          ctx.fillStyle = Qt.rgba(card.errTone.r, card.errTone.g, card.errTone.b, 0.55)
          for (var j = 0; j < entries.length; j++) {
            if (entries[j].pt[2] === 1) ctx.fillRect(entries[j].x - barW / 2, latTop, barW, latH)
          }

          function yLat(v) {
            return latBottom - (Math.min(v, maxLat) / maxLat) * (latH - 12)
          }

          // Helper to draw a polyline inside one zone (so history & live don't jump across empty gap)
          function drawLine(fromIdx, count, color, lw, valueFn) {
            if (count < 2) return
            ctx.strokeStyle = color
            ctx.lineWidth = lw
            ctx.beginPath()
            var started = false
            for (var idx = fromIdx; idx < fromIdx + count; idx++) {
              var v = valueFn(entries[idx].pt)
              if (v === null) { started = false; continue }
              var y = yLat(v)
              if (!started) { ctx.moveTo(entries[idx].x, y); started = true }
              else ctx.lineTo(entries[idx].x, y)
            }
            ctx.stroke()
          }

          var totFn = function(pt) { return (pt[1] === null && pt[0] === null) ? null : (pt[1] || 0) + (pt[0] || 0) }
          var locFn = function(pt) { return pt[0] }
          drawLine(0, hn, card.wanLineTone, 1.8, totFn)
          drawLine(0, hn, card.localLineTone, 1.5, locFn)
          drawLine(hn, ln, card.wanLineTone, 1.8, totFn)
          drawLine(hn, ln, card.localLineTone, 1.5, locFn)

          // Butterfly averaged speed bars (sqrt scaled):
          //   Upload (↑) grows UP from center in cool blue; Download (↓) grows DOWN in green.
          var sqrtMax = Math.sqrt(maxRate)
          for (var b = 0; b < entries.length; b++) {
            var bx = entries[b].x - barW / 2
            var pt = entries[b].pt
            var rxb = pt.length > 3 ? (pt[3] || 0) : 0
            var txb = pt.length > 4 ? (pt[4] || 0) : 0
            if (txb > 0) {
              var th = Math.max(1.5, (Math.sqrt(txb) / sqrtMax) * halfVolH)
              ctx.fillStyle = Qt.rgba(card.upTone.r, card.upTone.g, card.upTone.b, 0.88)
              ctx.fillRect(bx, volMid - th, barW, th)
            }
            if (rxb > 0) {
              var rh = Math.max(1.5, (Math.sqrt(rxb) / sqrtMax) * halfVolH)
              ctx.fillStyle = Qt.rgba(card.downTone.r, card.downTone.g, card.downTone.b, 0.85)
              ctx.fillRect(bx, volMid + 0.5, barW, rh)
            }
          }

          // Corner scale & zone labels
          ctx.font = "11px monospace"
          ctx.fillStyle = card.dim
          ctx.fillText(maxLat + "ms", 2, latTop + 11)
          ctx.fillText("60s", splitX + 4, latTop + 11)
          var maxLbl = "√ " + card.fmtRate(maxRate)
          ctx.fillText(maxLbl, Math.max(64, width - ctx.measureText(maxLbl).width - 2), volTop + 11)
          ctx.fillStyle = card.upTone
          ctx.fillText(card.t("chart.up"), 2, volTop + 11)
          ctx.fillStyle = card.downTone
          ctx.fillText(card.t("chart.down"), 2, volTop + volH - 2)
        }
      }
    }
  }

  Rectangle { width: parent.width; height: 1; color: card.hairline }

  // ---- 4. Network Path Diagram (Laptop -> Router/Hotspot -> [VPN/Gated] -> Internet)
  Row {
    width: parent.width
    spacing: Style.space(6)

    readonly property real nodeW: Style.space(86)
    readonly property real legW: Math.max(Style.space(52), (width - nodeW * 3 - spacing * 4) / 2)

    // Node 1: Laptop (+ Proxy badge if behind proxy)
    Column {
      width: parent.nodeW
      spacing: 2
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: "󰌢"
        color: card.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.title
      }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.t("node.laptop")
        color: card.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true
      }
      Rectangle {
        visible: card.proxyHost !== ""
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(parent.width, proxyTxt.implicitWidth + Style.space(8))
        height: proxyTxt.implicitHeight + 2
        radius: 2
        color: Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.10)
        border.color: Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.32)
        border.width: 1
        Text {
          id: proxyTxt
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: card.t("tag.proxy")
          color: card.infoTone
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          font.bold: true
        }
      }
    }

    // Leg 1: Local / Wi-Fi / Hotspot
    Column {
      width: parent.legW
      spacing: Style.space(4)
      anchors.verticalCenter: parent.verticalCenter
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.stats && card.stats.gw_quiet ? "quiet" : card.fmtMs(card.stats ? card.stats.local_ms : null)
        color: card.localTone
        font.family: Style.font.family
        font.pixelSize: Style.font.title
        font.bold: true
      }
      Rectangle { width: parent.width; height: 2; color: card.localTone }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.isHotspot ? card.t("leg.hotspot") : (card.isWifi ? card.t("leg.wifi") : card.t("leg.local"))
        color: card.isHotspot ? card.warnTone : card.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }
    }

    // Node 2: Router or Phone Hotspot (+ METERED pill)
    Column {
      width: parent.nodeW
      spacing: 2
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.isHotspot ? "󱄙" : "󰑩"
        color: card.netState === "offline-local" ? card.errTone : (card.isMetered ? card.warnTone : card.fg)
        font.family: Style.font.family
        font.pixelSize: Style.font.title
      }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.isHotspot ? card.t("node.hotspot") : card.t("node.router")
        color: card.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true
      }
      Rectangle {
        visible: card.isMetered
        anchors.horizontalCenter: parent.horizontalCenter
        width: metTxt.implicitWidth + Style.space(8)
        height: metTxt.implicitHeight + 2
        radius: 2
        color: Qt.rgba(card.warnTone.r, card.warnTone.g, card.warnTone.b, 0.16)
        border.color: Qt.rgba(card.warnTone.r, card.warnTone.g, card.warnTone.b, 0.45)
        border.width: 1
        Text {
          id: metTxt
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: card.t("tag.metered")
          color: card.warnTone
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          font.bold: true
        }
      }
      Text {
        visible: !card.isMetered
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.link && card.link.gateway ? card.link.gateway : "—"
        color: card.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
      }
    }

    // Leg 2: ISP / WAN (+ VPN or Gated SIGN-IN badge directly on the leg)
    Column {
      width: parent.legW
      spacing: Style.space(4)
      anchors.verticalCenter: parent.verticalCenter
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.fmtMs(card.stats ? card.stats.wan_ms : null)
        color: card.internetTone
        font.family: Style.font.family
        font.pixelSize: Style.font.title
        font.bold: true
      }
      Rectangle { width: parent.width; height: 2; color: card.internetTone }
      Rectangle {
        visible: card.isCaptive || card.hasVpn
        anchors.horizontalCenter: parent.horizontalCenter
        width: legBadgeTxt.implicitWidth + Style.space(8)
        height: legBadgeTxt.implicitHeight + 2
        radius: 2
        color: card.isCaptive
          ? Qt.rgba(card.warnTone.r, card.warnTone.g, card.warnTone.b, 0.18)
          : Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.10)
        border.color: card.isCaptive
          ? Qt.rgba(card.warnTone.r, card.warnTone.g, card.warnTone.b, 0.5)
          : Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.32)
        border.width: 1
        Text {
          id: legBadgeTxt
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: card.isCaptive ? card.t("tag.gated") : (card.hasVpn ? "VPN · " + card.link.vpn_iface : "")
          color: card.isCaptive ? card.warnTone : card.infoTone
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          font.bold: true
        }
      }
      Text {
        visible: !card.isCaptive && !card.hasVpn
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.t("leg.wan")
        color: card.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }
    }

    // Node 3: Internet (neutral theme text when healthy, tinted only on fault/gate)
    Column {
      width: parent.nodeW
      spacing: 2
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.isCaptive ? "󰦝" : "󰖟"
        color: card.isCaptive ? card.warnTone
          : (card.netState === "offline-wan" || card.netState === "offline-local" || card.netState === "no-link" || card.severity === "bad"
              ? card.errTone : card.fg)
        font.family: Style.font.family
        font.pixelSize: Style.font.title
      }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.t("node.internet")
        color: card.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true
      }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: card.isCaptive
          ? card.t("status.captive")
          : (card.snapshot && card.snapshot.anchor
              ? card.snapshot.anchor + (card.snapshot.failover_used ? "*" : "")
              : "1.1.1.1")
        color: card.isCaptive ? card.warnTone : card.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
      }
    }
  }

  // Three compact health meters: Wi-Fi (Signal · Retries) grouped left, Jitter on right
  Column {
    visible: card.link && card.link.kind !== "none"
    width: parent.width
    spacing: Style.space(7)

    readonly property var sig: card.isWifi && card.link && card.link.signal_dbm !== null
      ? card.signalQuality(card.link.signal_dbm) : null
    readonly property var ret: card.isWifi && card.link && card.link.tx_retries_pct !== null && card.link.tx_retries_pct !== undefined
      ? card.retriesQuality(card.link.tx_retries_pct) : null
    readonly property var jit: card.stats && card.stats.jitter_ms !== null
      ? card.jitterQuality(card.stats.jitter_ms) : null

    Row {
      id: metersRow
      width: parent.width
      spacing: Style.space(12)

      readonly property int visibleCount: (parent.sig ? 1 : 0) + (parent.ret ? 1 : 0) + 1
      readonly property real cellW: (width - spacing * (visibleCount - 1)) / visibleCount

      // 1. Wi-Fi Signal
      Column {
        visible: metersRow.parent.sig !== null
        width: metersRow.cellW
        spacing: Style.space(4)

        Item {
          width: parent.width
          height: sigLbl.implicitHeight
          Text {
            id: sigLbl
            textFormat: Text.PlainText
            text: card.t("wifi.signal")
            color: card.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
          Text {
            anchors.right: parent.right
            textFormat: Text.PlainText
            text: card.link && card.link.signal_dbm !== null ? card.link.signal_dbm + " dBm" : "—"
            color: metersRow.parent.sig ? metersRow.parent.sig.tone : card.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }

        Rectangle {
          width: parent.width
          height: 5
          radius: 2
          color: card.hairline
          Rectangle {
            width: metersRow.parent.sig ? parent.width * metersRow.parent.sig.pct : 0
            height: parent.height
            radius: 2
            color: metersRow.parent.sig ? metersRow.parent.sig.tone : card.dim
          }
        }
      }

      // 2. Wi-Fi Retries (grouped right beside Signal)
      Column {
        visible: metersRow.parent.ret !== null
        width: metersRow.cellW
        spacing: Style.space(4)

        Item {
          width: parent.width
          height: retLbl.implicitHeight
          Text {
            id: retLbl
            textFormat: Text.PlainText
            text: card.t("wifi.retries")
            color: card.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
          Text {
            anchors.right: parent.right
            textFormat: Text.PlainText
            text: card.link && card.link.tx_retries_pct !== null && card.link.tx_retries_pct !== undefined
              ? (card.link.tx_retries_pct >= 10 ? Math.round(card.link.tx_retries_pct) : card.link.tx_retries_pct.toFixed(1)) + "%"
              : "—"
            color: metersRow.parent.ret ? metersRow.parent.ret.tone : card.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }

        Row {
          width: parent.width
          spacing: 3
          readonly property real pipW: (width - spacing * 3) / 4
          Repeater {
            model: 4
            Rectangle {
              required property int index
              width: parent.pipW
              height: 5
              radius: 2
              color: metersRow.parent.ret && index < metersRow.parent.ret.pips
                ? metersRow.parent.ret.tone
                : card.hairline
            }
          }
        }
      }

      // 3. End-to-End Jitter (right, matching WAN side of diagram)
      Column {
        width: metersRow.cellW
        spacing: Style.space(4)

        Item {
          width: parent.width
          height: jitLbl.implicitHeight
          Text {
            id: jitLbl
            textFormat: Text.PlainText
            text: card.t("stat.jitter")
            color: card.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
          Text {
            anchors.right: parent.right
            textFormat: Text.PlainText
            text: card.stats && card.stats.jitter_ms !== null ? card.fmtMs(card.stats.jitter_ms) : "—"
            color: metersRow.parent.jit ? metersRow.parent.jit.tone : card.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }

        Row {
          width: parent.width
          spacing: 3
          readonly property real pipW: (width - spacing * 3) / 4
          Repeater {
            model: 4
            Rectangle {
              required property int index
              width: parent.pipW
              height: 5
              radius: 2
              color: metersRow.parent.jit && index < metersRow.parent.jit.pips
                ? metersRow.parent.jit.tone
                : card.hairline
            }
          }
        }
      }
    }

    Text {
      visible: card.hardwareLine() !== ""
      textFormat: Text.PlainText
      text: card.hardwareLine() + (card.proxyHost !== "" ? " · proxy " + card.proxyHost : "")
      color: card.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
      width: parent.width
    }
  }

  Rectangle { width: parent.width; height: 1; color: card.hairline }

  // ---- 5. Relevant Events Log (bottom) -------------------------------------
  Column {
    width: parent.width
    spacing: Style.space(6)

    Item {
      width: parent.width
      height: dropsTitle.implicitHeight
      Text {
        id: dropsTitle
        textFormat: Text.PlainText
        text: card.t("drops.title")
        color: card.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }
      Text {
        anchors.right: parent.right
        visible: !card.drops || card.drops.length === 0
        textFormat: Text.PlainText
        text: card.t("drops.none")
        color: card.okTone
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }
    }

    Repeater {
      model: card.drops ? card.drops.slice(0, 5) : []

      Item {
        required property var modelData
        width: parent.width
        height: dropRow.implicitHeight

        Row {
          id: dropRow
          spacing: Style.space(8)
          width: parent.width - dropDur.implicitWidth - Style.space(10)

          Text {
            textFormat: Text.PlainText
            text: card.fmtClock(modelData.started_at)
            color: card.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }
          Text {
            textFormat: Text.PlainText
            text: "●"
            color: modelData.kind === "loss" ? card.warnTone : card.errTone
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }
          Text {
            textFormat: Text.PlainText
            text: modelData.summary || ""
            color: card.fg
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            elide: Text.ElideRight
            width: Math.max(0, parent.width - Style.space(62))
          }
        }

        Text {
          id: dropDur
          anchors.right: parent.right
          textFormat: Text.PlainText
          text: modelData.ongoing ? card.t("drops.ongoing") : card.fmtDur(modelData.duration_s)
          color: modelData.ongoing ? card.errTone : card.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }
      }
    }
  }
}
