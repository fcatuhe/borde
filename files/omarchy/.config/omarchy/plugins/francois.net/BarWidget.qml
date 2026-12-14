import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "francois.net"

  readonly property var service: bar && bar.shell ? bar.shell.serviceFor(moduleName) : null
  property var previewSnapshot: null
  readonly property var snap: previewSnapshot !== null ? previewSnapshot : (service ? service.snapshot : null)
  property bool popupOpen: false

  readonly property string anchorSetting: String(setting("anchor", "1.1.1.1"))
  readonly property bool notifySetting: setting("notifyOutage", true) !== false
  readonly property bool showSpeedButton: setting("showSpeedButton", true) !== false

  function syncServiceConfig() {
    if (service && service.configure) service.configure(anchorSetting, notifySetting)
  }

  onServiceChanged: syncServiceConfig()
  onAnchorSettingChanged: syncServiceConfig()
  onNotifySettingChanged: syncServiceConfig()
  Component.onCompleted: syncServiceConfig()

  function close() { popupOpen = false }

  function plain(s) {
    return String(s || "").replace(/[&<>]/g, "")
  }

  function fmtDur(s) {
    s = Math.max(0, Math.round(s || 0))
    if (s < 60) return s + "s"
    var m = Math.floor(s / 60)
    var r = s % 60
    return r > 0 ? m + "m" + r + "s" : m + "m"
  }

  readonly property string netState: snap && snap.net_state ? snap.net_state : "starting"
  readonly property string severity: snap && snap.severity ? snap.severity : "good"
  readonly property var stats: snap && snap.stats ? snap.stats : null
  readonly property var link: snap && snap.link ? snap.link : null
  readonly property bool hasVpn: !!(link && link.vpn_iface)
  // Only surface loss in the bar once >= 2 packets dropped in the 60 s window (>= 3%).
  readonly property bool highLoss: !!(stats && stats.lost >= 2 && stats.loss_pct >= 3)

  // Speedometer dial and color share the exact same severity mapping:
  //   good -> 󰓅 (normal) | warn -> 󰾅 (amber) | bad -> 󰾆 (red) | down -> fault glyph (red)
  readonly property string stateGlyph: {
    if (netState === "captive") return "󰦝"
    if (netState === "offline-local") return "󱚵"
    if (netState === "offline-wan" || netState === "no-link") return "󰲛"
    if (severity === "bad") return "󰾆"
    if (severity === "warn") return "󰾅"
    return "󰓅"
  }

  readonly property color okColor: bar ? bar.barForeground : Commons.Color.foreground
  readonly property color warnColor: "#e6b450"
  readonly property color errColor: bar ? bar.urgent : Commons.Color.urgent

  readonly property color barTone: {
    if (severity === "down" || severity === "bad") return errColor
    if (severity === "warn") return warnColor
    return okColor
  }

  readonly property string barText: {
    if (!snap) return stateGlyph + " …"
    if (netState === "no-link") return stateGlyph + " " + strings.t("bar.offline")
    if (netState === "captive") return stateGlyph + " " + strings.t("bar.captive")
    if (netState === "offline-local") return stateGlyph + " " + strings.t("bar.routerDown").arg(fmtDur(snap.down_s))
    if (netState === "offline-wan") return stateGlyph + " " + strings.t("bar.ispDown").arg(fmtDur(snap.down_s))

    var ms = stats && stats.total_ms !== null ? Math.round(stats.total_ms) + "ms" : "—"
    var suffix = ""
    if (netState === "degraded-local") suffix = "·" + strings.t("bar.wifi")
    else if (highLoss) suffix = "·" + strings.t("bar.lost").arg(stats.lost)
    var vpn = hasVpn ? " VPN" : ""
    return stateGlyph + " " + ms + suffix + vpn
  }

  readonly property string tipText: {
    if (!snap) return "Net: starting…"
    var lines = []
    if (link && link.ssid) lines.push(plain(link.ssid) + (link.signal_dbm !== null ? " (" + link.signal_dbm + " dBm)" : ""))
    else if (link && link.kind === "wired") lines.push("Wired (" + plain(link.iface) + ")")
    if (stats) {
      var l = stats.gw_quiet ? "quiet" : (stats.local_ms !== null ? stats.local_ms + "ms" : "—")
      var w = stats.wan_ms !== null ? stats.wan_ms + "ms" : "—"
      var lossStr = stats.lost > 0 ? " · " + stats.lost + "/" + stats.sent + " lost" : ""
      lines.push("local " + l + " · wan " + w + lossStr)
    }
    var tags = []
    if (link && link.hotspot) tags.push("Hotspot")
    else if (link && link.metered) tags.push("Metered")
    if (link && link.captive) tags.push("Gated sign-in")
    if (link && link.proxy) tags.push("Proxy " + plain(link.proxy))
    if (hasVpn) tags.push("VPN " + plain(link.vpn_iface))
    if (tags.length > 0) lines.push(tags.join(" · "))
    return lines.join("\n")
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barText
    foreground: root.barTone
    useActiveColor: false
    fontSize: Style.bar.iconFont
    horizontalMargin: 4
    tooltipText: root.tipText
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton) {
        if (root.service) root.service.runSpeedTest()
      } else {
        root.popupOpen = !root.popupOpen
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(450))
    contentHeight: popup.fittedContentHeight(netCard.implicitHeight)

    NetCard {
      id: netCard
      width: parent.width
      snapshot: root.snap
      showSpeedButton: root.showSpeedButton
      strings: strings
      onSpeedTestRequested: if (root.service) root.service.runSpeedTest()
    }
  }
}
