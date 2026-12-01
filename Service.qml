import QtQuick
import QtMultimedia
import Quickshell
import Quickshell.Io

// Headless playback engine for the USB MP3 Player. Kept loaded so music keeps
// playing while the bar widget is reloaded or its popup is closed.
Item {
  id: root

  property var shell: null

  readonly property string home: Quickshell.env("HOME")
  readonly property string user: Quickshell.env("USER")
  readonly property string cacheDir: (Quickshell.env("XDG_CACHE_HOME") || home + "/.cache") + "/usb-player"
  readonly property string binDir: localPath(Qt.resolvedUrl("bin"))
  readonly property string defaultRoot: "/run/media/" + user
  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || home + "/.local/state") + "/usb-player"

  property string folder: ""
  property var tracks: []
  // Play order: track indices, in folder order or shuffled. `pos` is the
  // current place in it and `index` the playing track (order[pos]).
  property var order: []
  property int pos: -1
  property int index: -1
  property bool shuffle: false
  // "off", "all" (wrap from the last track in the order to the first) or
  // "one" (replay the current track when it ends; Next still skips).
  property string repeat: "off"
  property bool scanning: false
  property string lastError: ""

  // path -> { title, artist, album, art }
  property var meta: ({})
  property var _pendingMeta: []
  property var _requestedMeta: ({})
  property int _consecutiveErrors: 0
  property bool _autoplayAfterScan: true
  property string _startTrack: ""

  // Where playback was, saved so a restart comes back to it (paused):
  // { folder, track, positionMs, order }. Kept as loaded until the folder
  // can be reopened, so a drive that isn't mounted yet doesn't erase it.
  property var _resume: null
  property bool _restoring: false
  property real _pendingSeekMs: -1

  // Spectrum of the playing track, computed by bin/spectrum from the file
  // itself and looked up by playback position, so it follows seeks/pauses.
  readonly property int barCount: 32
  readonly property int spectrumFps: 30
  readonly property int outputLatencyMs: 60
  property var levels: emptyLevels()
  // The waveform slice for the oscilloscope, -1..1, alongside the levels.
  property var wave: []
  property var _frames: ({})
  property var _waves: ({})
  property real _posValue: 0
  property real _posStamp: 0

  // Two decks so tracks can crossfade: `player` is the one playing the
  // current track, `_fadingDeck` the previous track while it fades out.
  property MediaPlayer player: deckA
  property MediaPlayer _fadingDeck: null
  // Overlap at the natural end of a track (0 = none), and when skipping.
  // A preference on the widget's shell.json entry (crossfadeSec).
  property int crossfadeMs: 5000
  // Start where the music starts and move on where it ends, skipping the
  // silence many rips have at either end (measured by bin/analyse).
  property bool skipSilence: true
  // Play every track at about the same loudness. Qt can't play above full
  // volume, so quiet tracks are only raised as far as the volume leaves room.
  property bool levelLoudness: true
  readonly property real targetLufs: -12
  // bars, scope (a single-line oscilloscope of the waveform), matrix (LED dot matrix), dots (a rotating ring of dots), helix (a
  // twisting double helix of dots), stars (a starfield), cloud (a point-cloud
  // terrain) or vector (a 3D wireframe terrain of the spectrum over time).
  // A preference, like the ones above.
  property string visualizerStyle: "bars"
  readonly property var visualizerStyles: ["bars", "scope", "matrix", "dots", "helix", "stars", "cloud", "vector"]
  readonly property int maxCrossfadeMs: 12000
  readonly property int skipFadeMs: 600

  readonly property bool hasTracks: tracks.length > 0
  readonly property bool playing: player.playbackState === MediaPlayer.PlayingState
  readonly property bool paused: player.playbackState === MediaPlayer.PausedState
  // Nothing is loaded after Stop, an eject or a restore, so no file on the
  // drive is held open; the track and spot are kept and loaded on play.
  readonly property bool loaded: String(player.source) !== ""
  property real _heldPositionMs: 0
  readonly property real position: loaded ? player.position : _heldPositionMs
  readonly property real duration: loaded ? player.duration : (_analysisVersion, heldDurationMs())
  // Bumped when a track's analysis arrives, so a held track's length (taken
  // from it before the file is loaded) updates.
  property int _analysisVersion: 0
  // Shown in the popup header after an eject, until something else happens.
  property string notice: ""
  property real volume: 0.8

  readonly property var current: infoAt(index)
  readonly property var previousTrack: infoAt(trackAtPos(pos - 1))
  readonly property var nextTrack: infoAt(trackAtPos(nextPos()))

  // ------------------------------------------------------------- helpers

  function localPath(url) {
    var s = String(url || "")
    if (s.indexOf("file://") === 0) s = s.substring(7)
    return decodeURIComponent(s)
  }

  function fileUrl(path) {
    if (!path) return ""
    return "file://" + String(path).split("/").map(encodeURIComponent).join("/")
  }

  function baseName(path) {
    var name = String(path || "").split("/").pop()
    return name.replace(/\.mp3$/i, "")
  }

  function emptyLevels() {
    var list = []
    for (var i = 0; i < barCount; i++) list.push(0)
    return list
  }

  function trackAtPos(p) {
    return p >= 0 && p < order.length ? order[p] : -1
  }

  // Fisher-Yates over a copy.
  function shuffled(list) {
    var a = list.slice()
    for (var i = a.length - 1; i > 0; i--) {
      var j = Math.floor(Math.random() * (i + 1))
      var t = a[i]; a[i] = a[j]; a[j] = t
    }
    return a
  }

  function folderOrder() {
    var a = new Array(tracks.length)
    for (var i = 0; i < a.length; i++) a[i] = i
    return a
  }

  function infoAt(i) {
    if (i < 0 || i >= tracks.length) return null
    var path = tracks[i]
    var m = meta[path] || {}
    return {
      index: i,
      path: path,
      title: m.title || baseName(path),
      artist: m.artist || "",
      album: m.album || "",
      art: m.art ? fileUrl(m.art) : ""
    }
  }

  function formatTime(ms) {
    if (!ms || ms < 0) return "0:00"
    var total = Math.floor(ms / 1000)
    var h = Math.floor(total / 3600)
    var m = Math.floor((total % 3600) / 60)
    var s = total % 60
    var ss = s < 10 ? "0" + s : "" + s
    if (h > 0) return h + ":" + (m < 10 ? "0" + m : m) + ":" + ss
    return m + ":" + ss
  }

  // ------------------------------------------------------------- actions

  // Scans path and plays it; with startTrack, playback starts at that file.
  function openFolder(path, autoplay, startTrack) {
    if (!path) return
    // Opening a folder (browser, search, restore) leaves playlist mode.
    playingPlaylist = ""
    _folderContext = null
    stop()
    _restoring = false
    _pendingSeekMs = -1
    _startTrack = startTrack || ""
    notice = ""
    folder = path
    tracks = []
    order = []
    pos = -1
    index = -1
    lastError = ""
    _autoplayAfterScan = autoplay !== false
    _scanBuffer = []
    scanning = true
    scanProc.command = [binDir + "/scan", path]
    scanProc.running = true
  }

  // Plays track i (an index into tracks), keeping the play order.
  function play(i) {
    if (i < 0 || i >= tracks.length) return
    var p = order.indexOf(i)
    if (p < 0) return
    playAt(p)
  }

  // Plays position p of the order. With fadeMs > 0 and something playing,
  // the current track fades out on its deck while p fades in on the other.
  function playAt(p, fadeMs) {
    var i = trackAtPos(p)
    if (i < 0) return
    var fade = fadeMs === undefined ? skipFadeMs : fadeMs
    _pendingSeekMs = -1
    var old = player
    var incoming = player === deckA ? deckB : deckA
    finishFade()
    if (fade > 0 && old.playbackState === MediaPlayer.PlayingState) {
      _fadingDeck = old
      old.fadeTo(0, fade, Easing.InSine)       // cos curve
      incoming.gain = 0
      incoming.fadeTo(1, fade, Easing.OutSine) // sin curve: equal power
    } else {
      old.halt()
      incoming.gain = 1
    }
    pos = p
    index = i
    lastError = ""
    notice = ""
    _heldPositionMs = 0
    _listenedMs = 0
    _counted = false
    resetSpectrum()
    var start = musicStartMs(tracks[i])
    if (start > 0) _pendingSeekMs = start
    _posValue = start
    _posStamp = Date.now()
    incoming.trackPath = tracks[i]
    incoming.level = levelFor(tracks[i])
    player = incoming
    player.source = fileUrl(tracks[i])
    player.play()
    requestNearbyMeta()
  }

  // Cuts off a track that is still fading out.
  function finishFade() {
    if (_fadingDeck) _fadingDeck.halt()
    _fadingDeck = null
  }

  // Where playback goes when the current track ends by itself, or -1.
  function autoNextPos() {
    return repeat === "one" ? pos : nextPos()
  }

  function heldDurationMs() {
    var a = index >= 0 ? _analysis[tracks[index]] : null
    return a ? a.durationMs : 0
  }

  function togglePlay() {
    if (!hasTracks) return
    if (index < 0) { playAt(0); return }
    if (!loaded) { resumeHeld(); return }
    if (playing) { finishFade(); player.pause() }
    else player.play()
  }

  // Position Next goes to: wraps with repeat-all, -1 at the end otherwise.
  function nextPos() {
    if (pos + 1 < order.length) return pos + 1
    return repeat === "all" && order.length > 0 ? 0 : -1
  }

  function next() {
    var p = nextPos()
    if (p >= 0) playAt(p)
  }

  function previous() {
    // Like most players: a press a few seconds in restarts the track.
    if (!loaded) { playAt(Math.max(0, pos - (_heldPositionMs > 3000 ? 0 : 1)), 0); return }
    if (player.position > 3000 || pos <= 0) { player.position = musicStartMs(tracks[index]); if (!playing) player.play() }
    else playAt(pos - 1)
  }

  // Loads the current track and plays it from the held spot.
  function resumeHeld() {
    var at = _heldPositionMs
    playAt(pos, 0)
    if (at > 0) { _pendingSeekMs = at; _posValue = at }
  }

  // Shuffle on: what has played stays as history and the rest is shuffled.
  // Shuffle off: back to folder order, carrying on from the current track.
  function setShuffle(on) {
    shuffle = on
    if (!hasTracks) return
    if (on) {
      var history = pos >= 0 ? order.slice(0, pos + 1) : []
      var played = ({})
      for (var k = 0; k < history.length; k++) played[history[k]] = true
      var rest = folderOrder().filter(function(i) { return !played[i] })
      order = history.concat(shuffled(rest))
    } else {
      order = folderOrder()
      if (index >= 0) pos = index
    }
    requestNearbyMeta()
  }

  function toggleShuffle() {
    setShuffle(!shuffle)
  }

  function setRepeat(mode) {
    if (mode === "off" || mode === "all" || mode === "one") repeat = mode
  }

  // off -> all -> one -> off
  function cycleRepeat() {
    repeat = repeat === "off" ? "all" : repeat === "all" ? "one" : "off"
    requestNearbyMeta()
  }

  // Stop also lets go of every file the player has open (both decks, the
  // visualizer and the tag/loudness scans), so the drive can be unmounted
  // or unplugged safely. Play loads the track again.
  function stop() {
    finishFade()
    player.stop()
    releaseFiles(false)
    _heldPositionMs = 0
  }

  // full: also stop folder scans and search indexing (for an eject).
  function releaseFiles(full) {
    finishFade()
    var decks = [deckA, deckB]
    for (var k = 0; k < decks.length; k++) {
      decks[k].halt()
      decks[k].source = ""
      decks[k].trackPath = ""
    }
    resetSpectrum()
    analyseProc.running = false
    _pendingAnalysis = []
    _requestedAnalysis = ({})
    infoProc.running = false
    _pendingMeta = []
    // Anything asked for but not yet read is asked for again later.
    var requested = ({})
    for (var path in meta) requested[path] = true
    _requestedMeta = requested
    if (full) {
      scanProc.running = false
      scanning = false
      indexProc.running = false
      indexing = false
    }
  }

  // Releases the drive the current folder is on, then unmounts and powers
  // it off (bin/eject). Only drives udisks mounted under /run/media/$USER.
  readonly property string ejectPath: {
    var media = "/run/media/" + user + "/"
    if (folder.indexOf(media) === 0) return folder
    var t = index >= 0 ? String(tracks[index] || "") : ""
    return t.indexOf(media) === 0 ? t : ""
  }
  readonly property bool ejectable: ejectPath !== ""
  property bool ejecting: false

  function eject() {
    if (!ejectable || ejecting) return
    _resume = resumePoint()   // replugging the drive comes back to this spot
    saveTimer.restart()
    var path = ejectPath
    playingPlaylist = ""
    _folderContext = null
    stop()
    releaseFiles(true)
    tracks = []
    order = []
    pos = -1
    index = -1
    folder = ""
    searchResults = []
    lastError = ""
    notice = "Ejecting…"
    ejecting = true
    ejectProc.command = [binDir + "/eject", path]
    ejectProc.running = true
  }

  Process {
    id: ejectProc
    stdout: SplitParser {
      onRead: function(line) {
        try {
          var r = JSON.parse(line)
          root.notice = r.message || ""
          if (!r.ok) root.lastError = r.message || "Could not eject"
        } catch (e) {}
      }
    }
    onExited: root.ejecting = false
  }

  function seek(ms) {
    if (!loaded) { _heldPositionMs = Math.max(0, ms); return }
    if (!player.seekable) return
    var to = Math.max(0, Math.min(ms, player.duration))
    player.position = to
    // Tell media clients straight away, with where it's going: the player
    // reports its new position a moment later.
    mprisSend(true, to)
  }

  function setCrossfade(ms) {
    crossfadeMs = Math.round(Math.max(0, Math.min(maxCrossfadeMs, ms)))
  }

  // Preference changes the user makes (popup controls, IPC). The widget
  // saves these to its shell.json entry; values the widget applies from
  // that entry use the plain setters and don't come back through here.
  signal preferencesEdited(var changes)

  // Set once a widget has applied its shell.json preferences. The service
  // outlives plugin reloads, so after one it already holds current values.
  property bool preferencesApplied: false

  function editPreference(key, value) {
    if (key === "crossfadeSec") {
      setCrossfade(Number(value) * 1000)
      preferencesEdited({ crossfadeSec: Math.round(crossfadeMs / 1000) })
    } else if (key === "visualizerStyle") {
      if (visualizerStyles.indexOf(value) < 0) return
      visualizerStyle = value
      preferencesEdited({ visualizerStyle: value })
    } else if (key === "skipSilence" || key === "levelLoudness") {
      root[key] = value === true || value === "true"
      var changes = {}
      changes[key] = root[key]
      preferencesEdited(changes)
    }
  }

  function setVolume(v) {
    volume = Math.max(0, Math.min(1, v))
  }

  // ------------------------------------------------------------- metadata

  function requestNearbyMeta() {
    var wanted = [pos, pos + 1, pos - 1, pos + 2, nextPos()]
    for (var k = 0; k < wanted.length; k++) requestMeta(trackAtPos(wanted[k]))
    // The playing track first, then whatever plays next.
    requestAnalysis(trackAtPos(pos))
    requestAnalysis(trackAtPos(autoNextPos()))
    requestAnalysis(trackAtPos(nextPos()))
  }

  // Queues tag/artwork lookup for track i; the "Up next" list calls this
  // for each row as it scrolls into view.
  function requestMeta(i) {
    if (i < 0 || i >= tracks.length) return
    requestMetaPath(tracks[i])
  }

  function requestMetaPath(path) {
    if (!path || _requestedMeta[path]) return
    _requestedMeta[path] = true
    _pendingMeta = _pendingMeta.concat([path])
    pumpMeta()
  }

  function pumpMeta() {
    if (infoProc.running || _pendingMeta.length === 0) return
    var batch = _pendingMeta.slice(0, 4)
    _pendingMeta = _pendingMeta.slice(4)
    infoProc.command = [binDir + "/track-info", cacheDir].concat(batch)
    infoProc.running = true
  }

  function applyMeta(line) {
    var parsed
    try { parsed = JSON.parse(line) } catch (e) { return }
    if (!parsed || !parsed.path) return
    var next = ({})
    for (var key in meta) next[key] = meta[key]
    next[parsed.path] = parsed
    meta = next
  }

  // omarchy-shell usbplayer <toggle|next|previous|stop|eject|surprise|history|playlists|playlistCreate <n>|playlistHighlight <n>|playlistAdd|playlistPlay <n>|playlistStop|visualizer <bars|scope|matrix|dots|helix|stars|cloud|vector|cycle>|shuffle|crossfade <s>|volume <0-100>|search <q>|results|playResult <n>|reindex|repeat <off|all|one|cycle>|open <dir>|status>
  // so playback can be bound to keys in ~/.config/hypr/bindings.lua.
  IpcHandler {
    target: "usbplayer"
    function toggle(): void { root.togglePlay() }
    function next(): void { root.next() }
    function previous(): void { root.previous() }
    function stop(): void { root.stop() }
    function eject(): void { root.eject() }
    // Plays a random album you haven't played yet.
    function surprise(): void { root.surprise() }
    // Play history: counts and recent plays (refreshed in the background).
    function history(): string { root.refreshHistory(); return JSON.stringify(root.historyStats) }
    function mpris(): string { return JSON.stringify({ running: mprisProc.running, last: JSON.parse(root._mprisLast || "null") }) }
    function playlists(): string {
      return JSON.stringify({ playlists: root.playlists, highlighted: root.highlightedPlaylist,
        playing: root.playingPlaylist, view: root.playlistView })
    }
    function playlistCreate(name: string): void { root.createPlaylist(name) }
    function playlistHighlight(name: string): void { root.highlightedPlaylist = name }
    // Adds the current track to the highlighted playlist.
    function playlistAdd(): void { root.addCurrentToPlaylist() }
    function playlistPlay(name: string): void { root.playPlaylist(name, "") }
    function playlistStop(): void { root.exitPlaylist() }
    // bars | scope | matrix | dots | helix | stars | cloud | vector | cycle
    function visualizer(style: string): void {
      var all = root.visualizerStyles
      root.editPreference("visualizerStyle", style === "cycle"
        ? all[(all.indexOf(root.visualizerStyle) + 1) % all.length] : style)
    }
    function open(path: string): void { root.openFolder(path, true) }
    function seek(seconds: real): void { root.seek(seconds * 1000) }
    function shuffle(): void { root.toggleShuffle() }
    function crossfade(seconds: real): void { root.editPreference("crossfadeSec", Math.round(seconds)) }
    function volume(percent: real): void { root.setVolume(percent / 100) }
    function reindex(): void { root.ensureIndex("", true) }
    function skipSilence(on: bool): void { root.editPreference("skipSilence", on) }
    function levelLoudness(on: bool): void { root.editPreference("levelLoudness", on) }
    // Starts a drive-wide search; read it back with `results`.
    function search(query: string): void { root.ensureIndex(""); root.search(query) }
    function results(): string {
      return JSON.stringify({ query: root.searchQuery, searching: root.searching, indexing: root.indexing,
        indexedTracks: root.indexedTracks, results: root.searchResults })
    }
    // Plays result n (0-based) of the last search.
    function playResult(n: int): void { root.playResult(root.searchResults[n]) }
    // "cycle" steps off -> all -> one, like the button.
    function repeat(mode: string): void { if (mode === "cycle") root.cycleRepeat(); else root.setRepeat(mode) }
    function status(): string {
      return JSON.stringify({
        folder: root.folder, tracks: root.tracks.length, scanning: root.scanning,
        playing: root.playing, position: root.position, duration: root.duration,
        current: root.current, previous: root.previousTrack, next: root.nextTrack,
        shuffle: root.shuffle, repeat: root.repeat, crossfade: root.crossfadeMs / 1000,
        volume: Math.round(root.volume * 100),
        skipSilence: root.skipSilence, levelLoudness: root.levelLoudness, visualizer: root.visualizerStyle,
        analysis: root._analysis[root.tracks[root.index]] || null,
        levelDb: Math.round(20 * Math.log(root.player.level) / Math.LN10 * 10) / 10,
        fading: root._fadingDeck !== null, gains: [Math.round(deckA.gain * 100), Math.round(deckB.gain * 100)],
        upNext: root.order.slice(root.pos + 1, root.pos + 7).map(function(i) { return root.infoAt(i) }),
        spectrumFrames: Object.keys(root._frames).length, levels: root.levels.map(function(v) { return Math.round(v * 100) }),
        playingPlaylist: root.playingPlaylist, highlightedPlaylist: root.highlightedPlaylist,
        error: root.lastError, loaded: root.loaded, notice: root.notice, ejectable: root.ejectable,
      })
    }
  }

  // ------------------------------------------------------------- MPRIS

  // bin/mpris publishes the player on the session bus as an MPRIS player, so
  // media keys (via Omarchy's media service), lock screens and playerctl can
  // see and control it. State goes to it on stdin, commands come back on
  // stdout; it exits when the shell (and so its stdin) goes away.
  readonly property string pluginId: "io.github.buddymoots.usb-mp3-player"
  property string _mprisLast: ""
  property int _mprisTrack: 0       // bumped per track, for unique track ids
  property int _mprisRestarts: 0

  // Anything a media client shows; a change sends the state (debounced).
  readonly property var _mprisWatch: [playing, paused, loaded, index, current, shuffle, repeat,
    volume, duration, hasTracks, _heldPositionMs > 0]
  on_MprisWatchChanged: mprisTimer.restart()

  // atMs: the position to report, when the player hasn't caught up yet.
  function mprisSend(seeked, atMs) {
    if (!mprisProc.running) return
    var info = current
    var has = hasTracks && info !== null
    var status = playing ? "Playing"
      : loaded && paused ? "Paused"
      : has && !loaded && _heldPositionMs > 0 ? "Paused"
      : "Stopped"
    var state = {
      status: status,
      title: has ? info.title : "",
      artist: has ? info.artist : "",
      album: has ? info.album : "",
      art: has ? info.art : "",
      url: has ? fileUrl(info.path) : "",
      trackId: has ? "/org/mpris/MediaPlayer2/track/t" + _mprisTrack : "/org/mpris/MediaPlayer2/TrackList/NoTrack",
      lengthUs: Math.round(duration * 1000),
      positionUs: Math.round((atMs !== undefined ? atMs : position) * 1000),
      canNext: nextPos() >= 0,
      canPrev: hasTracks && index >= 0,
      canPlay: hasTracks,
      shuffle: shuffle,
      loop: repeat === "one" ? "Track" : repeat === "all" ? "Playlist" : "None",
      volume: volume
    }
    if (seeked) state.seeked = true
    _mprisLast = JSON.stringify(state)
    mprisProc.write(_mprisLast + "\n")
  }

  function mprisCommand(line) {
    var c
    try { c = JSON.parse(line) } catch (e) { return }
    if (c.cmd === "play") { if (!playing) togglePlay() }
    else if (c.cmd === "pause") { if (playing) togglePlay() }
    else if (c.cmd === "playPause") togglePlay()
    else if (c.cmd === "stop") stop()
    else if (c.cmd === "next") next()
    else if (c.cmd === "previous") previous()
    else if (c.cmd === "seekBy") seek(position + Number(c.us) / 1000)
    else if (c.cmd === "seekTo") seek(Number(c.us) / 1000)
    else if (c.cmd === "volume") setVolume(Number(c.value))
    else if (c.cmd === "shuffle") setShuffle(c.value === true)
    else if (c.cmd === "loop") setRepeat(c.value === "Track" ? "one" : c.value === "Playlist" ? "all" : "off")
    else if (c.cmd === "raise") { if (shell && typeof shell.summon === "function") shell.summon(pluginId, "{}") }
    else if (c.cmd === "open") openUri(String(c.uri || ""))
  }

  // A file or folder handed over by another app: play the folder (from the
  // file if one was given).
  function openUri(uri) {
    var path = localPath(uri)
    if (!path) return
    if (/\.mp3$/i.test(path)) openFolder(path.substring(0, path.lastIndexOf("/")) || "/", true, path)
    else openFolder(path, true)
  }

  Timer {
    id: mprisTimer
    interval: 150
    onTriggered: root.mprisSend(false)
  }

  // Keeps clients' progress bars honest while playing.
  Timer {
    interval: 5000
    repeat: true
    running: root.playing
    onTriggered: root.mprisSend(false)
  }

  Process {
    id: mprisProc
    command: ["setpriv", "--pdeathsig", "TERM", "python3", "-I", root.binDir + "/mpris"]
    running: true
    stdinEnabled: true
    stdout: SplitParser {
      onRead: function(line) { root.mprisCommand(line) }
    }
    onRunningChanged: if (running) mprisTimer.restart()
    // If it dies, bring it back, but don't loop forever if it can't start.
    onExited: if (root._mprisRestarts++ < 5) mprisRestart.restart()
  }

  Timer {
    id: mprisRestart
    interval: 3000
    onTriggered: mprisProc.running = true
  }

  // ------------------------------------------------------------- history

  // Every play is logged by bin/history (in dataDir/history.tsv) once half
  // the track, or four minutes, has actually been heard. "Surprise me" picks
  // a random album from the search index none of whose tracks is in it.
  property real _listenedMs: 0
  property bool _counted: false
  property bool surprising: false
  property bool _surpriseAfterIndex: false
  property string _noticeAfterScan: ""
  property var historyStats: ({ plays: 0, tracks: 0, albums: 0, recent: [] })

  Timer {
    interval: 1000
    repeat: true
    running: root.playing
    onTriggered: root.countListening(1000)
  }

  function countListening(ms) {
    if (_counted || index < 0) return
    _listenedMs += ms
    var need = duration > 0 ? Math.max(10000, Math.min(240000, duration / 2)) : 240000
    if (_listenedMs < need) return
    _counted = true
    helperCommand(["python3", "-I", binDir + "/history", dataDir, "add", tracks[index]], function(r) {})
  }

  function refreshHistory() {
    helperCommand(["python3", "-I", binDir + "/history", dataDir, "stats"], function(r) {
      if (r && r.recent) historyStats = r
    })
  }

  // The album a track belongs to (cd1/, disc 2/ ... folded into the folder
  // above), as bin/history and search see it.
  function albumOf(path) {
    var folder = String(path).substring(0, String(path).lastIndexOf("/"))
    var last = folder.substring(folder.lastIndexOf("/") + 1)
    return /^(cd|disc|disk)\s*\d+$/i.test(last) ? folder.substring(0, folder.lastIndexOf("/")) : folder
  }

  function surprise() {
    if (surprising) return
    surprising = true
    flash("Picking an album you haven't played…")
    // Make sure the index is current first (quick when it is).
    _surpriseAfterIndex = true
    ensureIndex("")
  }

  function pickSurprise() {
    var playingAlbum = index >= 0 ? albumOf(tracks[index]) : ""
    helperCommand(["python3", "-I", binDir + "/history", dataDir, "surprise", indexFile, playingAlbum], function(r) {
      surprising = false
      if (!r || !r.ok) { flash(r && r.error ? r.error : "Couldn't pick an album"); return }
      var left = r.unplayed - 1
      _noticeAfterScan = "Surprise: " + r.name + " · " + (left === 0 ? "the last album you haven't played"
        : left.toLocaleString(Qt.locale(), "f", 0) + (left === 1 ? " album" : " albums") + " still unplayed")
      openFolder(r.path, true)
    })
  }

  // ------------------------------------------------------------- playlists

  // Playlists are .m3u8 files in playlistDir, managed by bin/playlist. One
  // is highlighted: the + button adds the current track to it. Playing a
  // playlist saves the folder spot (_folderContext) and switching it off
  // goes back there.
  readonly property string dataDir: (Quickshell.env("XDG_DATA_HOME") || home + "/.local/share") + "/usb-player"
  readonly property string playlistDir: dataDir + "/playlists"
  property var playlists: []              // [{ name, count }]
  property string highlightedPlaylist: ""
  property string playingPlaylist: ""     // "" while playing a folder
  property var playlistView: null         // { name, tracks: [{ path, available }] }
  property string playlistError: ""
  property var _folderContext: null
  property bool _restoringPlaylist: false
  property bool _playAfterRestore: false
  property var _plQueue: []
  property var _plJob: null
  property string _plOutput: ""

  Component.onCompleted: refreshPlaylists()

  // Runs bin/playlist commands one at a time; done(result) gets its JSON.
  function playlistCommand(args, done) {
    helperCommand(["python3", "-I", binDir + "/playlist", playlistDir].concat(args), done)
  }

  // Runs small helper commands (playlists, history) one at a time;
  // done(result) gets the JSON they print.
  function helperCommand(command, done) {
    _plQueue = _plQueue.concat([{ command: command, done: done }])
    pumpPlaylist()
  }

  function pumpPlaylist() {
    if (playlistProc.running || _plQueue.length === 0) return
    _plJob = _plQueue[0]
    _plQueue = _plQueue.slice(1)
    _plOutput = ""
    playlistProc.command = _plJob.command
    playlistProc.running = true
  }

  Process {
    id: playlistProc
    stdout: SplitParser {
      onRead: function(line) { root._plOutput += line }
    }
    onExited: {
      var result
      try { result = JSON.parse(root._plOutput) } catch (e) { result = { ok: false, error: "The playlist helper failed" } }
      var job = root._plJob
      root._plJob = null
      if (job && job.done) job.done(result)
      root.pumpPlaylist()
    }
  }

  // A short message in the popup header that clears itself.
  function flash(message) {
    notice = message
    noticeTimer.restart()
  }

  Timer {
    id: noticeTimer
    interval: 4000
    property string shown: ""
    onRunningChanged: if (running) shown = root.notice
    onTriggered: if (root.notice === shown) root.notice = ""
  }

  function refreshPlaylists() {
    playlistCommand(["list"], function(r) {
      if (!r.playlists) return
      playlists = r.playlists
      var names = r.playlists.map(function(p) { return p.name })
      if (names.indexOf(highlightedPlaylist) < 0) highlightedPlaylist = names.length ? names[0] : ""
    })
  }

  function createPlaylist(name) {
    playlistError = ""
    playlistCommand(["create", String(name || "")], function(r) {
      if (!r.ok) { playlistError = r.error; return }
      highlightedPlaylist = r.name
      refreshPlaylists()
    })
  }

  function renamePlaylist(from, to) {
    playlistError = ""
    playlistCommand(["rename", from, String(to || "")], function(r) {
      if (!r.ok) { playlistError = r.error; return }
      if (highlightedPlaylist === from) highlightedPlaylist = r.name
      if (playingPlaylist === from) playingPlaylist = r.name
      if (playlistView && playlistView.name === from) viewPlaylist(r.name)
      refreshPlaylists()
    })
  }

  function deletePlaylist(name) {
    playlistError = ""
    if (playingPlaylist === name) exitPlaylist()
    playlistCommand(["delete", name], function(r) {
      if (!r.ok) { playlistError = r.error; return }
      if (playlistView && playlistView.name === name) playlistView = null
      refreshPlaylists()
    })
  }

  // Shows a playlist's tracks in the Playlists view.
  function viewPlaylist(name) {
    playlistCommand(["read", name], function(r) {
      if (!r.tracks) { playlistError = r.error || ""; playlistView = null; return }
      playlistView = { name: r.name, tracks: r.tracks }
      for (var i = 0; i < r.tracks.length && i < 200; i++) requestMetaPath(r.tracks[i].path)
    })
  }

  // The + button: the current track into the highlighted playlist.
  function addCurrentToPlaylist() {
    var target = highlightedPlaylist
    if (!target || index < 0) return false
    var path = tracks[index]
    playlistCommand(["add", target, path], function(r) {
      if (!r.ok) { flash(r.error); return }
      flash(r.added ? "Added to " + target : "Already in " + target)
      refreshPlaylists()
      if (playlistView && playlistView.name === target) viewPlaylist(target)
      if (r.added && playingPlaylist === target) appendToPlaying(path)
    })
    return true
  }

  function removeFromPlaylist(name, i) {
    if (!playlistView || playlistView.name !== name || !playlistView.tracks[i]) return
    var path = playlistView.tracks[i].path
    playlistCommand(["remove", name, String(i)], function(r) {
      if (!r.ok) { playlistError = r.error; return }
      refreshPlaylists()
      viewPlaylist(name)
      if (playingPlaylist === name) removeFromPlaying(path)
    })
  }

  // The playing playlist changed underneath us: keep playing, keep order.
  function appendToPlaying(path) {
    if (tracks.indexOf(path) >= 0) return
    var t = tracks.length
    tracks = tracks.concat([path])
    if (shuffle) {
      var at = pos + 1 + Math.floor(Math.random() * (order.length - pos))
      order = order.slice(0, at).concat([t]).concat(order.slice(at))
    } else {
      order = order.concat([t])
    }
  }

  function removeFromPlaying(path) {
    var t = tracks.indexOf(path)
    if (t < 0) return
    var current = index >= 0 ? tracks[index] : ""
    tracks = tracks.filter(function(p, i) { return i !== t })
    order = order.filter(function(i) { return i !== t }).map(function(i) { return i > t ? i - 1 : i })
    if (path !== current) {
      index = tracks.indexOf(current)
      pos = order.indexOf(index)
      return
    }
    // The playing track was removed: move on to what came after it.
    if (!tracks.length) { exitPlaylist(); return }
    var p = Math.min(pos, order.length - 1)
    if (playing) playAt(p)
    else { stop(); pos = p; index = order[p] }
  }

  // Switches to playing a playlist (from startPath if given).
  function playPlaylist(name, startPath) {
    playlistCommand(["read", name], function(r) {
      if (!r.tracks) { flash(r.error || "Could not open " + name); return }
      var avail = r.tracks.filter(function(t) { return t.available }).map(function(t) { return t.path })
      var missing = r.tracks.length - avail.length
      if (!avail.length) {
        flash(r.tracks.length ? "Nothing in " + name + " is available (drive not connected?)" : name + " is empty")
        return
      }
      if (!playingPlaylist && hasTracks && index >= 0)
        _folderContext = { folder: folder, tracks: tracks, order: order, pos: pos, index: index, positionMs: position }
      playingPlaylist = r.name
      folder = ""
      tracks = avail
      var start = startPath ? avail.indexOf(startPath) : -1
      if (start < 0) start = shuffle ? Math.floor(Math.random() * avail.length) : 0
      if (shuffle) {
        var rest = folderOrder().filter(function(i) { return i !== start })
        order = [start].concat(shuffled(rest))
      } else {
        order = folderOrder()
      }
      playAt(order.indexOf(start))
      if (missing) flash(missing + (missing === 1 ? " track" : " tracks") + " in " + r.name + " not available right now")
    })
  }

  // Back from a playlist to the folder spot it was started from.
  function exitPlaylist() {
    if (!playingPlaylist) return
    var wasPlaying = playing
    var ctx = _folderContext
    playingPlaylist = ""
    _folderContext = null
    if (ctx && ctx.resumeOnly) {
      // Saved before a restart: rescan the folder, then carry on there.
      stop()
      tracks = []
      _resume = ctx.resumeOnly
      _playAfterRestore = wasPlaying
      openFolder(ctx.resumeOnly.folder, false)
      _restoring = true    // after: openFolder clears it
      return
    }
    if (!ctx) {
      stop()
      tracks = []
      order = []
      pos = -1
      index = -1
      folder = ""
      return
    }
    folder = ctx.folder
    tracks = ctx.tracks
    order = ctx.order
    if (wasPlaying) {
      playAt(ctx.pos)
      if (ctx.positionMs > 0) { _pendingSeekMs = ctx.positionMs; _posValue = ctx.positionMs }
    } else {
      stop()
      pos = ctx.pos
      index = ctx.index
      _heldPositionMs = ctx.positionMs
      _posValue = ctx.positionMs
    }
    requestNearbyMeta()
  }

  function togglePlaylist(name) {
    if (playingPlaylist === name) exitPlaylist()
    else playPlaylist(name, "")
  }

  // After a restart in playlist mode: load it, held at the saved spot.
  function restorePlaylist(saved) {
    _restoringPlaylist = true
    playlistCommand(["read", saved.playlist], function(r) {
      _restoringPlaylist = false
      if (!r.tracks) { _resume = saved.folderResume || null; if (_resume) restoreIfPending(); return }
      var avail = r.tracks.filter(function(t) { return t.available }).map(function(t) { return t.path })
      var t = avail.indexOf(saved.track)
      if (t < 0) return   // drive not there yet: tried again when the popup opens
      playingPlaylist = r.name
      folder = ""
      tracks = avail
      var o = saved.order
      var valid = shuffle && o && o.length === avail.length && o.every(function(i) { return i >= 0 && i < avail.length })
      order = valid ? o : folderOrder()
      pos = order.indexOf(t)
      index = t
      _folderContext = saved.folderResume ? { resumeOnly: saved.folderResume } : null
      _heldPositionMs = saved.positionMs || 0
      _posValue = _heldPositionMs
      requestNearbyMeta()
    })
  }

  // ------------------------------------------------------------- analysis

  // path -> { startMs, endMs, durationMs, lufs }
  property var _analysis: ({})
  property var _pendingAnalysis: []
  property var _requestedAnalysis: ({})

  function requestAnalysis(i) {
    if (i < 0 || i >= tracks.length) return
    var path = tracks[i]
    if (_requestedAnalysis[path]) return
    _requestedAnalysis[path] = true
    _pendingAnalysis = _pendingAnalysis.concat([path])
    pumpAnalysis()
  }

  // One file at a time (about a second each), so the playing track's
  // result is never stuck behind a batch.
  function pumpAnalysis() {
    if (analyseProc.running || _pendingAnalysis.length === 0) return
    var path = _pendingAnalysis[0]
    _pendingAnalysis = _pendingAnalysis.slice(1)
    analyseProc.command = ["setpriv", "--pdeathsig", "TERM", "nice", "-n", "10",
      "python3", "-I", binDir + "/analyse", cacheDir, path]
    analyseProc.running = true
  }

  function applyAnalysis(line) {
    var a
    try { a = JSON.parse(line) } catch (e) { return }
    if (!a || !a.path || !(a.durationMs > 0)) return
    _analysis[a.path] = a
    _analysisVersion++
    // A deck already playing this track picks up its level now, and skips
    // the lead-in if it is still in it.
    var decks = [deckA, deckB]
    for (var k = 0; k < decks.length; k++) {
      var d = decks[k]
      if (d.trackPath !== a.path) continue
      d.fadeLevel(levelFor(a.path))
      var start = musicStartMs(a.path)
      if (d === player && playing && start > 0 && d.position < start) d.position = start
    }
  }

  function musicStartMs(path) {
    var a = skipSilence ? _analysis[path] : null
    return a ? a.startMs : 0
  }

  // Where the current track's music ends: the end of the file unless
  // silence skipping knows better.
  function musicEndMs() {
    var a = skipSilence ? _analysis[tracks[index]] : null
    return a && a.endMs > 0 && a.endMs <= player.duration ? a.endMs : player.duration
  }

  // Linear volume factor bringing a track to targetLufs (1 when unknown).
  function levelFor(path) {
    var a = levelLoudness ? _analysis[path] : null
    if (!a || a.lufs === null || a.lufs === undefined) return 1
    var db = Math.max(-15, Math.min(9, targetLufs - a.lufs))
    return Math.pow(10, db / 20)
  }

  function relevel() {
    deckA.fadeLevel(levelFor(deckA.trackPath))
    deckB.fadeLevel(levelFor(deckB.trackPath))
  }

  Process {
    id: analyseProc
    stdout: SplitParser {
      onRead: function(line) { root.applyAnalysis(line) }
    }
    onExited: root.pumpAnalysis()
  }

  // ------------------------------------------------------------- settings

  property bool _settingsLoaded: false

  function applySettings(textValue) {
    var saved
    try { saved = JSON.parse(textValue || "{}") } catch (e) { saved = {} }
    if (saved && saved.resume && (saved.resume.folder || saved.resume.playlist) && saved.resume.track) _resume = saved.resume
    if (saved && typeof saved.highlightedPlaylist === "string") highlightedPlaylist = saved.highlightedPlaylist
    if (saved && typeof saved.volume === "number") setVolume(saved.volume)
    if (saved && typeof saved.shuffle === "boolean") setShuffle(saved.shuffle)
    if (saved && typeof saved.repeat === "string") setRepeat(saved.repeat)
    // Preferences saved here by older versions; the widget moves them into
    // its shell.json entry once (see BarWidget.qml), then they're dropped.
    var legacy = {}
    var found = false
    if (saved && typeof saved.crossfadeMs === "number") { legacy.crossfadeSec = Math.round(saved.crossfadeMs / 1000); found = true }
    if (saved && typeof saved.skipSilence === "boolean") { legacy.skipSilence = saved.skipSilence; found = true }
    if (saved && typeof saved.levelLoudness === "boolean") { legacy.levelLoudness = saved.levelLoudness; found = true }
    legacyPreferences = found ? legacy : null
    _settingsLoaded = true
    restoreIfPending()
  }

  // Reopens the saved folder at the saved track. Called at startup and again
  // when the popup opens, in case the drive has been mounted since.
  function restoreIfPending() {
    if (!_resume || hasTracks || scanning || _restoringPlaylist) return
    if (_resume.playlist) { restorePlaylist(_resume); return }
    openFolder(_resume.folder, false)
    _restoring = true    // after: openFolder clears it
  }

  function resumePoint() {
    if (!hasTracks || index < 0) return _resume
    var ctx = _folderContext
    return {
      folder: folder,
      playlist: playingPlaylist,
      track: tracks[index],
      positionMs: Math.round(position),
      order: shuffle ? order : null,
      // In playlist mode: the folder spot that switching it off returns to.
      folderResume: !playingPlaylist || !ctx ? null
        : ctx.resumeOnly ? ctx.resumeOnly
        : { folder: ctx.folder, track: ctx.tracks[ctx.index], positionMs: ctx.positionMs, order: shuffle ? ctx.order : null }
    }
  }

  // Called once the scan of a restored folder finishes.
  function finishRestore() {
    var saved = _resume
    _restoring = false
    if (!hasTracks) { folder = ""; lastError = ""; _playAfterRestore = false; return }  // drive not there yet
    var t = tracks.indexOf(saved.track)
    var o = saved.order
    var valid = shuffle && o && o.length === tracks.length && o.every(function(i) { return i >= 0 && i < tracks.length })
    order = valid ? o : (shuffle ? shuffled(folderOrder()) : folderOrder())
    if (t < 0) { pos = 0; index = order[0]; requestNearbyMeta(); return }
    pos = order.indexOf(t)
    index = t
    // Held, not loaded: no file on the drive is opened until play.
    _heldPositionMs = saved.positionMs || 0
    _posValue = _heldPositionMs
    requestNearbyMeta()
    if (_playAfterRestore) {
      _playAfterRestore = false
      resumeHeld()
    }
  }

  // Preferences from an older settings file, waiting for the widget to move
  // them into shell.json: { crossfadeSec, skipSilence, levelLoudness }.
  property var legacyPreferences: null

  function dropLegacyPreferences() {
    legacyPreferences = null
    saveTimer.restart()   // rewrite the file without them
  }

  // Crossfade length, skip silence and level volume are preferences: they
  // live inline on the widget's shell.json entry, which the widget applies
  // here and writes back when they change. Only playback state is saved in
  // this file. Saving waits for a pause in changes, so a drag writes once.
  onVolumeChanged: if (_settingsLoaded) saveTimer.restart()
  onShuffleChanged: if (_settingsLoaded) saveTimer.restart()
  onRepeatChanged: if (_settingsLoaded) saveTimer.restart()
  onLevelLoudnessChanged: relevel()
  onIndexChanged: {
    _mprisTrack++
    if (_settingsLoaded && !_restoring) saveTimer.restart()
  }
  onHighlightedPlaylistChanged: if (_settingsLoaded) saveTimer.restart()
  onPlayingPlaylistChanged: if (_settingsLoaded) saveTimer.restart()

  // Keep the saved position roughly current while playing.
  Timer {
    interval: 10000
    repeat: true
    running: root.playing
    onTriggered: saveTimer.restart()
  }

  Timer {
    id: saveTimer
    interval: 600
    onTriggered: {
      mkdirProc.running = true
    }
  }

  Process {
    id: mkdirProc
    command: ["mkdir", "-p", root.stateDir]
    onExited: {
      var state = {
        volume: root.volume, shuffle: root.shuffle, repeat: root.repeat,
        highlightedPlaylist: root.highlightedPlaylist,
        resume: root._restoring ? root._resume : root.resumePoint()
      }
      // Kept until the widget has moved them, so they can't be lost.
      if (root.legacyPreferences) {
        state.crossfadeMs = root.legacyPreferences.crossfadeSec * 1000
        state.skipSilence = root.legacyPreferences.skipSilence
        state.levelLoudness = root.legacyPreferences.levelLoudness
      }
      settingsFile.setText(JSON.stringify(state, null, 2) + "\n")
    }
  }

  FileView {
    id: settingsFile
    path: root.stateDir + "/settings.json"
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: root.applySettings(text())
    onLoadFailed: root.applySettings("")
  }

  // ------------------------------------------------------------- search

  // Drive-wide search over an index of every mp3 under the browse root,
  // built by bin/index and refreshed daily or when drives change.
  readonly property string indexFile: cacheDir + "/index.tsv"
  property string indexRoot: defaultRoot
  property bool indexing: false
  property int indexedTracks: 0
  property string searchQuery: ""
  property bool searching: false
  property var searchResults: []
  property var _searchBuffer: []

  // force = rebuild even when the index is fresh.
  function ensureIndex(rootPath, force) {
    if (rootPath) indexRoot = rootPath
    if (indexing) return
    indexing = true
    indexProc.command = ["setpriv", "--pdeathsig", "TERM", "python3", "-I", binDir + "/index",
      indexRoot, indexFile].concat(force ? [] : ["--if-stale"])
    indexProc.running = true
  }

  // While a search runs, a newer query waits for it and then runs; the
  // older results are dropped.
  function search(query) {
    searchQuery = String(query || "")
    // One letter matches nearly everything; wait for a second.
    if (searchQuery.replace(/[^0-9A-Za-z\u00C0-\uFFFF]/g, "").length < 2) {
      searching = false
      searchResults = []
      return
    }
    searching = true
    if (searchProc.running) return
    if (indexing && indexedTracks === 0) return   // runs when the index is ready
    _searchBuffer = []
    _searchedQuery = searchQuery
    searchProc.command = ["python3", "-I", binDir + "/search", indexFile, searchQuery]
    searchProc.running = true
  }

  property string _searchedQuery: ""

  // An album result plays the album; a track result plays its album from it.
  function playResult(result) {
    if (!result) return
    if (result.kind === "album") openFolder(result.path, true)
    else if (result.kind === "track") openFolder(result.albumPath, true, result.path)
  }

  Process {
    id: indexProc
    stdout: SplitParser {
      onRead: function(line) {
        var m = /^built (\d+)/.exec(String(line))
        if (m) root.indexedTracks = Number(m[1])
      }
    }
    onExited: function(code) {
      root.indexing = false
      indexMeta.reload()
      if (root.searchQuery && !searchProc.running) root.search(root.searchQuery)
      if (root._surpriseAfterIndex) { root._surpriseAfterIndex = false; root.pickSurprise() }
    }
  }

  FileView {
    id: indexMeta
    path: root.indexFile + ".json"
    watchChanges: false
    printErrors: false
    onLoaded: {
      try { root.indexedTracks = JSON.parse(text()).tracks || 0 } catch (e) {}
    }
  }

  Process {
    id: searchProc
    stdout: SplitParser {
      onRead: function(line) {
        try { root._searchBuffer.push(JSON.parse(line)) } catch (e) {}
      }
    }
    onExited: {
      if (root._searchedQuery !== root.searchQuery) { root.search(root.searchQuery); return }
      root.searching = false
      root.searchResults = root._searchBuffer
    }
  }

  // ------------------------------------------------------------- processes

  property var _scanBuffer: []

  Process {
    id: scanProc
    stdout: SplitParser {
      onRead: function(line) {
        var path = String(line || "")
        if (path) root._scanBuffer.push(path)
      }
    }
    onExited: function(code) {
      root.scanning = false
      root.tracks = root._scanBuffer
      root._scanBuffer = []
      root.meta = ({})
      root._requestedMeta = ({})
      root._pendingMeta = []
      if (root._restoring) { root.finishRestore(); return }
      if (root.tracks.length === 0) {
        root.lastError = "No mp3 files found in this folder"
        return
      }
      var start = root._startTrack ? root.tracks.indexOf(root._startTrack) : -1
      root._startTrack = ""
      if (root.shuffle && start >= 0) {
        // The chosen track first, the rest of the album shuffled after it.
        var rest = root.folderOrder().filter(function(i) { return i !== start })
        root.order = [start].concat(root.shuffled(rest))
      } else {
        root.order = root.shuffle ? root.shuffled(root.folderOrder()) : root.folderOrder()
      }
      if (root._autoplayAfterScan) root.playAt(Math.max(0, root.order.indexOf(start)))
      else { root.pos = 0; root.index = root.order[0]; root.requestNearbyMeta() }
      if (root._noticeAfterScan) { root.flash(root._noticeAfterScan); root._noticeAfterScan = "" }
    }
  }

  Process {
    id: infoProc
    stdout: SplitParser {
      onRead: function(line) { root.applyMeta(line) }
    }
    onExited: root.pumpMeta()
  }

  // ------------------------------------------------------------- spectrum

  // Playback position interpolated between MediaPlayer's coarse updates.
  function playbackMs() {
    if (!playing) return _posValue
    return _posValue + (Date.now() - _posStamp)
  }

  // (Re)start analysis at the current position. Frames already buffered are
  // kept, so pausing and resuming within analysed audio costs nothing.
  function startSpectrum() {
    if (!playing || index < 0) { stopSpectrum(); return }
    var frame = Math.floor(playbackMs() / 1000 * spectrumFps)
    // Already have the next second buffered: resume from where it stops.
    var from = frame
    while (_frames[from] !== undefined && from < frame + spectrumFps) from++
    launchSpectrum(["setpriv", "--pdeathsig", "TERM", "python3", "-I", binDir + "/spectrum",
      tracks[index], String(from / spectrumFps), String(barCount), String(spectrumFps)])
  }

  // A Process that is still exiting ignores being started again, which left
  // the visualizer without data for a whole track after quick track changes
  // and seeks. So a new run waits for the old one to exit (onExited).
  property var _spectrumNext: null
  property int _spectrumGap: 0      // timer ticks playing without a frame

  function launchSpectrum(command) {
    if (spectrumProc.running) {
      _spectrumNext = command
      spectrumProc.running = false
      return
    }
    _spectrumNext = null
    spectrumProc.command = command
    spectrumProc.running = true
  }

  function stopSpectrum() {
    _spectrumNext = null
    spectrumProc.running = false
  }

  function resetSpectrum() {
    stopSpectrum()
    _frames = ({})
    _waves = ({})
  }

  Process {
    id: spectrumProc
    onExited: {
      var next = root._spectrumNext
      root._spectrumNext = null
      if (next && root.playing) {
        spectrumProc.command = next
        spectrumProc.running = true
      }
    }
    stdout: SplitParser {
      onRead: function(line) {
        var halves = String(line || "").split("|")
        var parts = halves[0].split(";")
        if (parts.length < 2) return
        var values = new Array(parts.length - 1)
        for (var i = 1; i < parts.length; i++) values[i - 1] = (Number(parts[i]) || 0) / 100
        var frame = Number(parts[0])
        // Plain object writes; nothing binds to _frames/_waves directly.
        root._frames[frame] = values
        if (halves.length > 1) {
          var w = halves[1].split(",")
          for (var k = 0; k < w.length; k++) w[k] = (Number(w[k]) || 0) / 100
          root._waves[frame] = w
        }
      }
    }
  }

  // Seeking (or a restart via "previous") jumps away from the analysed audio.
  Connections {
    target: player
    function onPositionChanged() {
      var expected = root.playbackMs()
      root._posValue = player.position
      root._posStamp = Date.now()
      if (Math.abs(player.position - expected) > 1500) {
        root.startSpectrum()
        // A seek (or a restart) is a Seeked signal. The position property's
        // binding may not have caught up inside this handler yet.
        root.mprisSend(true, player.position)
      }

      // Start the next track early so the two overlap, timed from where the
      // music ends rather than the file. Short tracks overlap for at most a
      // third of their length. With no crossfade, a trimmed ending still
      // moves on as soon as the music stops.
      var end = root.musicEndMs()
      var left = end - player.position
      var overlap = Math.min(root.crossfadeMs, end / 3)
      var trimmed = end < player.duration - 300
      var due = overlap > 0 ? left <= overlap : (trimmed && left <= 0)
      if (end > 0 && root.playing && due && root.autoNextPos() >= 0)
        root.playAt(root.autoNextPos(), overlap > 0 ? Math.max(200, left) : 0)
    }
  }

  onPlayingChanged: {
    if (_settingsLoaded) saveTimer.restart()
    _posValue = player.position
    _posStamp = Date.now()
    if (playing) startSpectrum()
    else stopSpectrum()
  }

  Timer {
    interval: Math.round(1000 / root.spectrumFps)
    repeat: true
    running: root.playing || root.levels.some(function(v) { return v > 0.001 })
    onTriggered: {
      var list = []
      var at = Math.floor((root.playbackMs() - root.outputLatencyMs) / 1000 * root.spectrumFps)
      var frame = root.playing ? root._frames[at] : null
      for (var i = 0; i < root.barCount; i++) {
        // No data yet (just started, or paused): let bars fall to rest.
        list.push(frame ? frame[i] : root.levels[i] * 0.8)
      }
      root.levels = list
      // Safety net: playing, no spectrum for 1.5 s and nothing producing
      // one (a missed restart, or the helper died): start it again.
      root._spectrumGap = root.playing && !frame ? root._spectrumGap + 1 : 0
      if (root._spectrumGap > root.spectrumFps * 1.5 && !spectrumProc.running && !root._spectrumNext) {
        root._spectrumGap = 0
        root.startSpectrum()
      }
      var w = root.playing ? root._waves[at] : null
      // No slice: the trace relaxes back to a flat line.
      root.wave = w ? w : root.wave.map(function(v) { return v * 0.7 })
    }
  }

  // ------------------------------------------------------------- playback

  // One player with its own output; `gain` scales the shared volume so a
  // deck can fade without touching the user's volume setting.
  component Deck: MediaPlayer {
    id: deck
    property real gain: 1
    // Loudness levelling factor for the track on this deck.
    property real level: 1
    property string trackPath: ""

    audioOutput: AudioOutput { volume: Math.min(1, root.volume * deck.level) * deck.gain }

    // Eases to a new level so a correction mid-track isn't a jump.
    function fadeLevel(to) {
      levelAnim.stop()
      levelAnim.to = to
      levelAnim.start()
    }

    property NumberAnimation levelAnim: NumberAnimation {
      target: deck
      property: "level"
      duration: 1500
      easing.type: Easing.InOutQuad
    }

    function fadeTo(to, ms, curve) {
      fadeAnim.stop()
      fadeAnim.to = to
      fadeAnim.duration = ms
      fadeAnim.easing.type = curve
      fadeAnim.start()
    }

    function halt() {
      fadeAnim.stop()
      stop()
      gain = 1
    }

    onTrackPathChanged: levelAnim.stop()

    property NumberAnimation fadeAnim: NumberAnimation {
      target: deck
      property: "gain"
      onFinished: {
        if (deck.gain > 0.001 || deck === root.player) return
        deck.halt()
        if (root._fadingDeck === deck) root._fadingDeck = null
      }
    }

    onMediaStatusChanged: {
      if (deck !== root.player) return
      if (mediaStatus === MediaPlayer.BufferedMedia || mediaStatus === MediaPlayer.LoadedMedia) {
        root._consecutiveErrors = 0
        if (root._pendingSeekMs >= 0) { position = root._pendingSeekMs; root._pendingSeekMs = -1 }
      }
      // Only reached without a crossfade (turned off, or a seek past it).
      if (mediaStatus === MediaPlayer.EndOfMedia) {
        if (root.autoNextPos() >= 0) root.playAt(root.autoNextPos(), 0)
        else root.stop()
      }
    }

    onErrorOccurred: function(error, errorString) {
      if (deck !== root.player) return
      root._consecutiveErrors++
      root.lastError = errorString || "Could not play track"
      // A pulled USB stick fails every file; stop instead of racing through.
      if (root._consecutiveErrors < 3 && root.nextPos() >= 0)
        skipTimer.restart()
    }
  }

  Deck { id: deckA }
  Deck { id: deckB }

  Timer {
    id: skipTimer
    interval: 400
    onTriggered: root.next()
  }
}
