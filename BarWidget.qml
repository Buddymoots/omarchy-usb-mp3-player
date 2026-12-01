import QtQuick
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons
import qs.Commons as Commons

BarWidget {
  id: root
  moduleName: "io.github.buddymoots.usb-mp3-player"

  readonly property var svc: bar && bar.shell ? bar.shell.serviceFor("io.github.buddymoots.usb-mp3-player") : null
  readonly property var current: svc ? svc.current : null
  readonly property bool playing: svc ? svc.playing : false
  readonly property bool hasTracks: svc ? svc.hasTracks : false
  readonly property var levels: svc ? svc.levels : []

  // Any folder; a leading ~ means the home folder, as people write it by hand.
  readonly property string browseRoot: {
    var p = String(setting("rootPath", "") || "").trim()
    if (p === "~" || p.indexOf("~/") === 0) p = Quickshell.env("HOME") + p.substring(1)
    return p.replace(/(.)\/+$/, "$1") || (svc ? svc.defaultRoot : "/run/media")
  }
  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // ---- Popup (Panel.qml). Shape contract for shell summon/hide and the
  //      bar's popout switching: open/close/opened on the widget root, and
  //      closeForPopoutSwitch/popoutSwitchClosing forwarded to the panel.
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

  function open() {
    if (panelLoader.item) panelLoader.item.open()
  }

  function close() {
    if (panelLoader.item) panelLoader.item.close()
  }

  function togglePanel() {
    if (panelLoader.item) panelLoader.item.toggle()
  }

  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  function openPlaylists() {
    if (!panelLoader.item) return
    if (!opened) panelLoader.item.open()
    panelLoader.item.showPlaylists(true)
  }

  function openSearch(text) {
    if (!panelLoader.item) return
    panelLoader.item.openSearch()
    if (text !== undefined) panelLoader.item.setSearchText(text)
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = root
    if ("hostWidget" in target) target.hostWidget = root
  }

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  // ---- Preferences live inline on this widget's shell.json entry, like
  //      every Omarchy setting (and are listed in the manifest schema, so
  //      Omarchy's settings can edit them). They are applied to the service;
  //      changes made in the popup or over IPC are written back here.
  //
  //      Only keys actually present on the entry are applied (a missing key
  //      leaves the service on its manifest default). While the bar is still
  //      wiring a widget up it can briefly see empty settings, and applying
  //      defaults then would override the real values.
  readonly property var prefCrossfadeSec: setting("crossfadeSec", undefined)
  readonly property var prefSkipSilence: setting("skipSilence", undefined)
  readonly property var prefLevelLoudness: setting("levelLoudness", undefined)
  readonly property var prefVisualizerStyle: setting("visualizerStyle", undefined)

  //      After a plugin reload Omarchy rebuilds this widget from the bar
  //      layout as it was when the bar was last rebuilt, so settings changed
  //      since then (Omarchy patches those into live widgets only) arrive
  //      stale. The service survives reloads with the current values, so a
  //      widget ignores the settings it's created with if the service already
  //      has preferences, and applies only later, genuine changes.
  property bool _settled: false

  function applyPreferences() {
    if (!svc) return
    if (svc.preferencesApplied && !_settled) return
    if (prefCrossfadeSec !== undefined)
      svc.setCrossfade(Math.max(0, Math.min(12, Math.round(Number(prefCrossfadeSec) || 0))) * 1000)
    if (prefSkipSilence !== undefined) svc.skipSilence = prefSkipSilence === true || prefSkipSilence === "true"
    if (prefLevelLoudness !== undefined) svc.levelLoudness = prefLevelLoudness === true || prefLevelLoudness === "true"
    if (prefVisualizerStyle !== undefined && svc.visualizerStyles.indexOf(prefVisualizerStyle) >= 0)
      svc.visualizerStyle = prefVisualizerStyle
    if (_settled) svc.preferencesApplied = true
  }

  // The bar injects settings when it creates the widget and again on the
  // next event loop turn; half a second covers both.
  Timer {
    interval: 500
    running: true
    onTriggered: {
      root._settled = true
      if (root.svc && !root.svc.preferencesApplied) root.applyPreferences()
    }
  }

  // Rewrites the whole entry (updateEntryInline replaces it) with `changes`
  // on top of the current settings; applied locally first so the UI doesn't
  // wait for the shell.json round trip.
  function saveSettings(changes) {
    if (!bar || !bar.shell || typeof bar.shell.updateEntryInline !== "function") return
    var entry = { id: root.moduleName }
    var dirty = false
    for (var k in root.settings) if (k !== "id") entry[k] = root.settings[k]
    for (var c in changes) {
      if (entry[c] !== changes[c]) dirty = true
      entry[c] = changes[c]
    }
    if (!dirty) return
    var local = {}
    for (var key in entry) if (key !== "id") local[key] = entry[key]
    root.settings = local   // the shell's own copy omits the id too
    bar.shell.updateEntryInline(root.moduleName, entry)
  }

  // Collected and written once edits pause, so dragging the crossfade
  // slider rewrites shell.json once rather than at every step.
  property var _pendingPrefs: ({})

  function savePreferences(changes) {
    for (var k in changes) _pendingPrefs[k] = changes[k]
    prefSaveTimer.restart()
  }

  Timer {
    id: prefSaveTimer
    interval: 600
    onTriggered: {
      var changes = root._pendingPrefs
      root._pendingPrefs = ({})
      root.saveSettings(changes)
    }
  }

  // Older versions kept these in the service's state file: move any the
  // entry doesn't have yet into shell.json, once. Waits a moment after
  // startup so it reads the entry the shell injected, not an empty default.
  function migratePreferences() {
    var legacy = svc ? svc.legacyPreferences : null
    if (!legacy) return
    var changes = {}
    for (var k in legacy) if (setting(k, undefined) === undefined) changes[k] = legacy[k]
    saveSettings(changes)
    svc.dropLegacyPreferences()
  }

  onPrefCrossfadeSecChanged: applyPreferences()
  onPrefSkipSilenceChanged: applyPreferences()
  onPrefLevelLoudnessChanged: applyPreferences()
  onPrefVisualizerStyleChanged: applyPreferences()
  onSvcChanged: {
    applyPreferences()
    if (svc && svc.legacyPreferences) migrateTimer.restart()
  }
  Component.onCompleted: applyPreferences()

  Timer {
    id: migrateTimer
    interval: 2000
    onTriggered: root.migratePreferences()
  }

  // Only edits the user made are written back, never values a widget
  // applied, so a widget being set up or torn down can't rewrite the entry.
  Connections {
    target: root.svc
    function onPreferencesEdited(changes) { root.savePreferences(changes) }
    function onLegacyPreferencesChanged() { if (root.svc.legacyPreferences) migrateTimer.restart() }
  }

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  // omarchy-shell io.github.buddymoots.usb-mp3-player <open|close|toggle|show|hide|search <text>|playlists>.
  // `omarchy-shell shell summon io.github.buddymoots.usb-mp3-player` opens it too, but summon
  // can't pass text, so search (e.g. a keybinding straight into search) is
  // here. Only the bar on the first screen answers, so multi-monitor setups
  // don't register the target twice.
  IpcHandler {
    target: "io.github.buddymoots.usb-mp3-player"
    enabled: Quickshell.screens.length > 0 && root.QsWindow.window !== null
      && root.QsWindow.window.screen === Quickshell.screens[0]
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.togglePanel() }
    function search(text: string): void { root.openSearch(text) }
    function playlists(): void { root.openPlaylists() }
  }

  // ------------------------------------------------------------- artwork colours
  // The visualizers are tinted with two colours taken from the cover: the
  // most vivid one, and the most vivid of a clearly different hue. Covers
  // with no real colour (or no artwork) fall back to the theme accent.
  ColorQuantizer {
    id: artPalette
    source: root.current && root.current.art ? root.current.art : ""
    depth: 3          // 8 colour buckets
    rescaleSize: 64
  }

  readonly property bool darkTheme: fg.hslLightness > 0.5
  readonly property var artColors: {
    var colours = artPalette.source != "" ? artPalette.colors : []
    var usable = []
    for (var i = 0; i < colours.length; i++) {
      var c = colours[i]
      if (c.hsvValue > 0.12 && c.hsvSaturation > 0.12) usable.push(c)
    }
    if (usable.length === 0) return [accent, Qt.lighter(accent, 1.35)]
    usable.sort(function(a, b) { return vividness(b) - vividness(a) })
    var first = usable[0]
    var second = null
    for (var k = 1; k < usable.length && !second; k++)
      if (hueDistance(usable[k], first) > 0.08) second = usable[k]
    var a = readable(first)
    return [a, second ? readable(second) : Qt.hsla(a.hslHue, a.hslSaturation, darkTheme ? 0.82 : 0.28, 1)]
  }

  // Animated so the bars blend into the next album's colours.
  property color vizColorA: accent
  property color vizColorB: Qt.lighter(accent, 1.35)
  Behavior on vizColorA { ColorAnimation { duration: 700 } }
  Behavior on vizColorB { ColorAnimation { duration: 700 } }
  onArtColorsChanged: {
    vizColorA = artColors[0]
    vizColorB = artColors[1]
  }

  function vividness(c) {
    return c.hsvSaturation * c.hsvValue
  }

  function hueDistance(a, b) {
    var d = Math.abs(a.hslHue - b.hslHue)
    return Math.min(d, 1 - d)
  }

  // Keeps the hue, makes it saturated and light (or dark) enough to stand
  // out against the popup in either a dark or a light theme.
  function readable(c) {
    var l = darkTheme ? Math.min(0.78, Math.max(0.58, c.hslLightness)) : Math.min(0.45, Math.max(0.28, c.hslLightness))
    return Qt.hsla(c.hslHue < 0 ? 0 : c.hslHue, Math.max(0.5, c.hslSaturation), l, 1)
  }

  // Colour of bar i of n: a sweep from the first colour to the second.
  function barColor(i, n) {
    var t = n > 1 ? i / (n - 1) : 0
    var a = vizColorA, b = vizColorB
    return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, 1)
  }
  implicitWidth: row.implicitWidth + Style.space(14)
  implicitHeight: barSize

  // ------------------------------------------------------------- bar item

  Row {
    id: row
    anchors.centerIn: parent
    spacing: Style.space(6)

    Text {
      id: glyph
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      text: "󰎆"
      color: root.playing ? root.fg : Qt.darker(root.fg, 1.5)
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
    }

    // Tiny spectrum next to the glyph while playing.
    Row {
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)
      visible: root.playing && !root.vertical
      height: glyph.height * 0.8

      Repeater {
        model: 5
        Rectangle {
          required property int index
          readonly property real level: {
            var l = root.levels
            if (!l || l.length === 0) return 0
            var i = Math.floor((index + 0.5) * l.length / 6)
            return l[i] || 0
          }
          width: Style.space(2)
          radius: width / 2
          height: Math.max(Style.space(2), parent.height * level)
          anchors.bottom: parent.bottom
          color: root.barColor(index, 5)
          Behavior on height { NumberAnimation { duration: 70 } }
        }
      }
    }

    // Titles too long for the slot scroll as a marquee (playing or paused)
    // while the popup is closed: start readable, pause, scroll one copy out
    // as a second copy follows it in, repeat. Stopping snaps back to the start.
    Item {
      id: scrollClip
      readonly property real gap: Style.space(40)
      readonly property bool needsScroll: labelText.implicitWidth > width
      readonly property bool scrolling: needsScroll && visible && !root.opened

      width: Math.min(180, labelText.implicitWidth)
      height: glyph.height
      clip: true
      anchors.verticalCenter: parent.verticalCenter
      visible: !root.vertical && root.current !== null

      function restart() {
        marquee.stop()
        marqueeRow.x = 0
        if (scrolling) marquee.start()
      }

      onScrollingChanged: restart()
      onWidthChanged: restart()

      Row {
        id: marqueeRow
        anchors.verticalCenter: parent.verticalCenter
        spacing: scrollClip.gap

        Text {
          id: labelText
          textFormat: Text.PlainText
          text: root.current ? root.current.title + (root.current.artist ? "  ·  " + root.current.artist : "") : ""
          color: root.fg
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          onTextChanged: scrollClip.restart()
        }
        Text {
          visible: scrollClip.needsScroll
          textFormat: Text.PlainText
          text: labelText.text
          color: root.fg
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }
      }

      SequentialAnimation {
        id: marquee
        loops: Animation.Infinite
        PauseAnimation { duration: 1800 }
        NumberAnimation {
          target: marqueeRow
          property: "x"
          from: 0
          to: -(labelText.implicitWidth + scrollClip.gap)
          // About 40 px a second, whatever the title length.
          duration: (labelText.implicitWidth + scrollClip.gap) * 25
          easing.type: Easing.Linear
        }
      }
    }
  }

  // A thin progress line under the title: how far through the track you
  // are, without opening the popup (hidden while it's open, since it has
  // its own). Faint track, filled in the artwork colour.
  Item {
    id: progressLine
    readonly property real fraction: root.svc && root.svc.duration > 0
      ? Math.max(0, Math.min(1, root.svc.position / root.svc.duration)) : 0
    x: row.x + scrollClip.x
    y: row.y + scrollClip.y + scrollClip.height + Math.max(1, Style.space(1))
    width: scrollClip.width
    height: Math.max(2, Style.space(2))
    visible: scrollClip.visible && root.svc !== null && root.svc.duration > 0 && !root.opened

    Rectangle {
      anchors.fill: parent
      radius: height / 2
      color: root.fg
      opacity: 0.15
    }
    Rectangle {
      width: parent.width * progressLine.fraction
      height: parent.height
      radius: height / 2
      color: root.vizColorA
    }
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton

    onClicked: function(mouse) {
      if (mouse.button === Qt.MiddleButton) { if (root.svc) root.svc.togglePlay() }
      else root.togglePanel()
    }
    onWheel: function(wheel) {
      if (!root.svc) return
      if (wheel.angleDelta.y > 0) root.svc.previous()
      else if (wheel.angleDelta.y < 0) root.svc.next()
    }
    onEntered: if (root.bar) root.bar.showTooltip(root, root.current
      ? root.current.title + (root.current.artist ? " — " + root.current.artist : "")
      : "USB MP3 Player — click to choose a folder")
    onExited: if (root.bar) root.bar.hideTooltip(root)
  }
}
