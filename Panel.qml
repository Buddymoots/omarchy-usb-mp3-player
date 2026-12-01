import QtQuick
import Qt.labs.folderlistmodel
import Quickshell
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// The USB MP3 Player popup: folder browser, drive-wide search and the player.
// BarWidget.qml owns the bar item, loads this panel and hands it the bar,
// the button to anchor against (anchorItem) and itself (hostWidget), whose
// service and artwork colours this panel reads.
Panel {
  id: root
  moduleName: "io.github.buddymoots.usb-mp3-player"
  ipcTarget: "io.github.buddymoots.usb-mp3-player"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  // The bar treats the widget as the popout's identity, so a click on another
  // bar icon closes this panel through it.
  readonly property var barIdentity: hostWidget || root

  readonly property var svc: hostWidget ? hostWidget.svc : null
  readonly property var current: svc ? svc.current : null
  readonly property bool playing: svc ? svc.playing : false
  readonly property bool hasTracks: svc ? svc.hasTracks : false
  readonly property var levels: svc ? svc.levels : []
  readonly property string browseRoot: hostWidget ? hostWidget.browseRoot : "/run/media"
  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  // Artwork colours: the popup's accent follows the album art (the same
  // colour as the visualizer, blending over when the album changes) unless
  // "artworkColours" is turned off in the widget's settings.
  readonly property bool artColours: {
    var v = hostWidget ? hostWidget.setting("artworkColours", true) : true
    return v !== false && v !== "false"
  }
  readonly property color accent: artColours && hostWidget ? hostWidget.vizColorA : Commons.Color.accent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  function barColor(i, n) {
    return hostWidget ? hostWidget.barColor(i, n) : accent
  }

  property bool browsing: false

  // ------------------------------------------------------------- playlists view
  property bool showingPlaylists: false
  property bool creatingPlaylist: false
  property string renamingPlaylist: ""
  property string confirmDelete: ""       // a playlist whose delete was clicked once
  property string openedPlaylist: ""      // playlist whose tracks are shown
  property bool editingText: false        // a name field has focus

  function showPlaylists(on) {
    showingPlaylists = on
    creatingPlaylist = false
    renamingPlaylist = ""
    confirmDelete = ""
    if (on) {
      browsing = false
      if (svc) svc.refreshPlaylists()
      if (openedPlaylist && svc) svc.viewPlaylist(openedPlaylist)
    }
  }

  function openPlaylist(name) {
    openedPlaylist = name
    if (svc) svc.viewPlaylist(name)
  }

  function startNewPlaylist() {
    creatingPlaylist = true
    Qt.callLater(function() { newPlaylistField.text = ""; newPlaylistField.forceActiveFocus() })
  }

  function trackTitle(path) {
    var m = svc && svc.meta ? svc.meta[path] : null
    return m && m.title ? m.title : String(path).split("/").pop().replace(/\.mp3$/i, "")
  }

  function trackArtist(path) {
    var m = svc && svc.meta ? svc.meta[path] : null
    return m && m.artist ? m.artist : ""
  }

  Timer {
    id: confirmDeleteTimer
    interval: 3000
    onTriggered: root.confirmDelete = ""
  }
  property string browsePath: browseRoot

  function open() {
    // Saved folder whose drive wasn't mounted at startup: try it again now.
    if (svc && !hasTracks) svc.restoreIfPending()
    awaitingRestore = svc !== null && svc.scanning && !hasTracks
    showingPlaylists = false
    browsing = !hasTracks && !awaitingRestore && !(svc && svc._restoringPlaylist)
    if (browsing) browsePath = browseRoot
    root.controller.show()
    if (browsing && svc) svc.ensureIndex(browseRoot)
  }

  function close() {
    root.controller.hide()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  property bool awaitingRestore: false

  // ------------------------------------------------------------- search
  readonly property bool searchActive: browsing && searchField.text.trim().length > 0
  property int resultIndex: -1

  // Search results with section headers, as list rows.
  readonly property var resultRows: {
    var results = svc ? svc.searchResults : []
    var albums = results.filter(function(r) { return r.kind === "album" })
    var tracks = results.filter(function(r) { return r.kind === "track" })
    var rows = []
    if (albums.length) rows.push({ kind: "header", label: "ALBUMS · " + albums.length })
    rows = rows.concat(albums)
    if (tracks.length) rows.push({ kind: "header", label: "TRACKS · " + tracks.length })
    return rows.concat(tracks)
  }

  onResultRowsChanged: resultIndex = firstResult()

  function firstResult() {
    for (var i = 0; i < resultRows.length; i++) if (resultRows[i].kind !== "header") return i
    return -1
  }

  function moveResult(step) {
    var i = resultIndex
    do { i += step } while (i >= 0 && i < resultRows.length && resultRows[i].kind === "header")
    if (i >= 0 && i < resultRows.length) {
      resultIndex = i
      resultList.positionViewAtIndex(i, ListView.Contain)
    }
  }

  function playResultRow(i) {
    var row = resultRows[i]
    if (!svc || !row || row.kind === "header") return
    svc.playResult(row)
    searchField.text = ""
    browsing = false
  }

  function setSearchText(text) {
    searchField.text = text
  }

  function openSearch() {
    if (!opened) open()
    if (!browsing) {
      browsePath = svc && svc.folder ? parentOf(svc.folder) : browseRoot
      browsing = true
    }
    Qt.callLater(function() { searchField.forceActiveFocus(); searchField.selectAll() })
  }

  onBrowsingChanged: {
    if (!browsing) return
    showingPlaylists = false
    if (svc) svc.ensureIndex(browseRoot)
  }

  // The retried folder still isn't there: fall back to the browser.
  Connections {
    target: root.svc
    function onScanningChanged() {
      if (!root.awaitingRestore || root.svc.scanning) return
      root.awaitingRestore = false
      if (!root.hasTracks && root.opened) {
        root.browsePath = root.browseRoot
        root.browsing = true
      }
    }
  }

  function parentOf(path) {
    var p = String(path).replace(/\/+$/, "")
    var cut = p.lastIndexOf("/")
    return cut <= 0 ? "/" : p.substring(0, cut)
  }

  function displayName(path) {
    var p = String(path || "").replace(/\/+$/, "")
    return p.split("/").pop() || "/"
  }

  // ------------------------------------------------------------- popup


  KeyboardPanel {
    id: popup
    anchorItem: root.anchorItem
    bar: root.bar
    owner: root.barIdentity
    open: root.opened
    focusTarget: root.browsing ? searchField : keyCatcher
    borderSpec: {
      var themed = Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Math.max(1, Style.space(2)))
      return root.artColours ? { color: root.accent, widths: themed.widths, gradient: null } : themed
    }
    contentWidth: popup.fittedContentWidth(Style.space(440))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    // Player keys. Typing in the search field bypasses this.
    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: searchField.activeFocus || root.editingText
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onActivateRequested: if (!root.browsing && root.svc) root.svc.togglePlay()
      onMoveRequested: function(dx, dy) {
        if (!root.svc || root.browsing) return
        if (dx > 0) root.svc.next()
        else if (dx < 0) root.svc.previous()
        if (dy !== 0) root.svc.setVolume(root.svc.volume - dy * 0.05)
      }
      onTextKey: function(t) {
        if (!root.svc) return
        if (t === "s") root.svc.toggleShuffle()
        else if (t === "r") root.svc.cycleRepeat()
        else if (t === "/" || t === "f") root.openSearch()
      }

      Column {
        id: column
        anchors.fill: parent
        spacing: Style.space(12)

        // Header
        Item {
          width: parent.width
          height: headerButtons.implicitHeight

          Column {
            anchors.left: parent.left
            anchors.right: headerButtons.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(1)

            Text {
              textFormat: Text.PlainText
              text: "󰎆  USB MP3 Player"
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
            }
            Text {
              textFormat: Text.PlainText
              width: parent.width
              elide: Text.ElideMiddle
              text: root.browsing ? root.browsePath
                : root.svc && root.svc.notice ? root.svc.notice
                : root.showingPlaylists ? "Playlists"
                : root.svc && root.svc.playingPlaylist ? "Playlist · " + root.svc.playingPlaylist
                : (root.svc && root.svc.folder ? root.svc.folder : "No folder selected")
              color: Qt.darker(root.fg, 1.6)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          Row {
            id: headerButtons
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)

            Button {
              accent: root.accent
              iconText: "\uf052"   // eject
              tooltipText: "Eject drive: stop, unmount and power it off so it can be unplugged"
              foreground: root.fg
              visible: !root.browsing && root.svc !== null && root.svc.ejectable
              enabled: root.svc !== null && !root.svc.ejecting
              onClicked: root.svc.eject()
            }
            Button {
              accent: root.accent
              iconText: "󰲸"
              tooltipText: root.showingPlaylists ? "Back to player" : "Playlists"
              foreground: root.fg
              selected: root.showingPlaylists
              visible: !root.browsing
              onClicked: root.showPlaylists(!root.showingPlaylists)
            }
            Button {
              accent: root.accent
              iconText: "\uf0d0"   // wand
              tooltipText: "Surprise me: play a random album you've never played"
              foreground: root.fg
              visible: !root.browsing
              enabled: root.svc !== null && !root.svc.surprising
              opacity: enabled ? 1 : 0.5
              onClicked: { root.showingPlaylists = false; root.svc.surprise() }
            }
            Button {
              accent: root.accent
              iconText: "󰍉"
              tooltipText: "Search all drives"
              foreground: root.fg
              visible: !root.browsing
              onClicked: root.openSearch()
            }
            Button {
              accent: root.accent
              iconText: root.browsing ? "󰎆" : "󰉋"
              tooltipText: root.browsing ? "Back to player" : "Choose folder"
              foreground: root.fg
              visible: !root.browsing || root.hasTracks
              onClicked: {
                if (!root.browsing) root.browsePath = root.svc && root.svc.folder ? root.parentOf(root.svc.folder) : root.browseRoot
                root.browsing = !root.browsing
              }
            }
          }
        }

        // ---------------------------------------------------- folder browser
        Column {
          id: browser
          visible: root.browsing
          width: parent.width
          spacing: Style.space(8)

          FolderListModel {
            id: folderModel
            folder: root.svc ? root.svc.fileUrl(root.browsePath) : ""
            showFiles: false
            showDirs: true
            showDotAndDotDot: false
            showHidden: false
            sortField: FolderListModel.Name
            caseSensitive: false
          }

          TextField {
            accent: root.accent
            id: searchField
            width: parent.width
            placeholderText: "󰍉  Search all drives: artist, album or song"
            foreground: root.fg
            font.family: root.fontFamily

            onTextChanged: searchDebounce.restart()

            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Down) { root.moveResult(1); event.accepted = true }
              else if (event.key === Qt.Key_Up) { root.moveResult(-1); event.accepted = true }
              else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                root.playResultRow(root.resultIndex)
                event.accepted = true
              } else if (event.key === Qt.Key_Escape) {
                if (text !== "") text = ""
                else root.close()
                event.accepted = true
              }
            }

            Timer {
              id: searchDebounce
              interval: 150
              onTriggered: if (root.svc) root.svc.search(searchField.text)
            }
          }

          Text {
            width: parent.width
            visible: text !== ""
            textFormat: Text.PlainText
            elide: Text.ElideRight
            text: {
              if (!root.svc) return ""
              if (root.svc.indexing && root.svc.indexedTracks === 0)
                return "Indexing your drives… the first time takes up to a minute"
              if (!root.searchActive)
                return root.svc.indexedTracks > 0 ? root.svc.indexedTracks.toLocaleString(Qt.locale(), "f", 0) + " tracks indexed" : ""
              if (root.svc.searching && root.resultRows.length === 0) return "Searching…"
              if (root.resultRows.length === 0) return "Nothing found for “" + searchField.text.trim() + "”"
              return "↑↓ to choose · Enter to play"
            }
            color: Qt.darker(root.fg, 1.6)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Row {
            spacing: Style.space(6)
            width: parent.width
            visible: !root.searchActive

            Button {
              accent: root.accent
              iconText: "󰁝"
              tooltipText: "Up"
              foreground: root.fg
              enabled: root.browsePath !== "/"
              opacity: enabled ? 1 : 0.4
              onClicked: root.browsePath = root.parentOf(root.browsePath)
            }
            Button {
              accent: root.accent
              iconText: "󱊟"
              tooltipText: "USB drives"
              foreground: root.fg
              onClicked: root.browsePath = root.browseRoot
            }
            Button {
              accent: root.accent
              text: "Play this folder"
              iconText: "󰐊"
              foreground: root.fg
              bordered: true
              onClicked: {
                if (root.svc) root.svc.openFolder(root.browsePath, true)
                root.browsing = false
              }
            }
          }

          BorderSurface {
            width: parent.width
            // Taller while searching: results are two-line rows under headers.
            height: root.searchActive ? Style.space(440) : Style.space(260)
            radius: Style.spacing.labelGap
            color: "transparent"
            borderSpec: Border.controlSpec("normal", root.fg, root.accent)

            Text {
              anchors.centerIn: parent
              width: parent.width - Style.space(32)
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
              visible: !root.searchActive && folderModel.status === FolderListModel.Ready && folderModel.count === 0
              text: root.browsePath === root.browseRoot
                ? "No USB drives mounted.\nPlug one in, or open it in the file manager to mount it."
                : "No sub-folders here.\nPress “Play this folder” to play its mp3s."
              color: Qt.darker(root.fg, 1.5)
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            ListView {
              id: resultList
              anchors.fill: parent
              anchors.margins: Style.space(4)
              visible: root.searchActive
              clip: true
              model: root.resultRows
              spacing: Style.space(2)
              boundsBehavior: Flickable.StopAtBounds

              delegate: Rectangle {
                id: resultRow
                required property var modelData
                required property int index
                readonly property bool header: modelData.kind === "header"
                readonly property bool isAlbum: modelData.kind === "album"

                width: resultList.width
                height: header ? Style.space(24) : Style.space(38)
                radius: Style.spacing.labelGap
                color: !header && (resultMouse.containsMouse || root.resultIndex === index)
                  ? Style.selectedFillFor(root.fg, root.accent) : "transparent"

                Text {
                  visible: resultRow.header
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.bottom: parent.bottom
                  anchors.bottomMargin: Style.space(2)
                  textFormat: Text.PlainText
                  text: resultRow.header ? resultRow.modelData.label : ""
                  color: root.accent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.letterSpacing: 1.2
                }

                Row {
                  visible: !resultRow.header
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(10)

                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(18)
                    horizontalAlignment: Text.AlignHCenter
                    text: resultRow.isAlbum ? "󰀥" : "󰎈"
                    color: Qt.darker(root.fg, 1.4)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }

                  Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Style.space(28)
                    spacing: Style.space(1)

                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      text: resultRow.modelData.name || ""
                      color: root.fg
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.bold: resultRow.isAlbum
                    }
                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      text: resultRow.header ? ""
                        : resultRow.isAlbum ? resultRow.modelData.tracks + (resultRow.modelData.tracks === 1 ? " track" : " tracks") + " · " + resultRow.modelData.where
                        : resultRow.modelData.album
                      color: Qt.darker(root.fg, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                }

                MouseArea {
                  id: resultMouse
                  anchors.fill: parent
                  enabled: !resultRow.header
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.playResultRow(resultRow.index)
                }
              }
            }

            ListView {
              id: folderList
              anchors.fill: parent
              anchors.margins: Style.space(4)
              visible: !root.searchActive
              clip: true
              model: folderModel
              spacing: Style.space(2)
              boundsBehavior: Flickable.StopAtBounds

              delegate: Rectangle {
                id: folderRow
                required property string fileName
                required property string filePath

                width: folderList.width
                height: Style.space(30)
                radius: Style.spacing.labelGap
                color: rowMouse.containsMouse ? Style.selectedFillFor(root.fg, root.accent) : "transparent"

                MouseArea {
                  id: rowMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.browsePath = folderRow.filePath
                }

                Text {
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.right: rowPlay.left
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  elide: Text.ElideRight
                  text: (root.browsePath === root.browseRoot ? "󱊟  " : "󰉋  ") + folderRow.fileName
                  color: root.fg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }

                Button {
                  accent: root.accent
                  id: rowPlay
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  iconText: "󰐊"
                  tooltipText: "Play everything in " + folderRow.fileName
                  foreground: root.fg
                  visible: rowMouse.containsMouse || hot
                  onClicked: {
                    if (root.svc) root.svc.openFolder(folderRow.filePath, true)
                    root.browsing = false
                  }
                }
              }
            }
          }
        }

        // ---------------------------------------------------- playlists
        Column {
          id: playlistsView
          visible: root.showingPlaylists && !root.browsing
          width: parent.width
          spacing: Style.space(8)

          readonly property var view: root.svc && root.svc.playlistView && root.svc.playlistView.name === root.openedPlaylist
            ? root.svc.playlistView : null

          // Playlist list header, or the opened playlist's header.
          Item {
            width: parent.width
            height: Math.max(plTitle.implicitHeight, newButton.implicitHeight)

            Row {
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(6)

              Button {
                accent: root.accent
                visible: root.openedPlaylist !== ""
                iconText: "󰅁"
                tooltipText: "All playlists"
                foreground: root.fg
                onClicked: root.openedPlaylist = ""
              }
              Text {
                id: plTitle
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: root.openedPlaylist !== ""
                  ? root.openedPlaylist.toUpperCase() + (playlistsView.view ? " · " + playlistsView.view.tracks.length : "")
                  : "PLAYLISTS" + (root.svc && root.svc.playlists.length ? " · " + root.svc.playlists.length : "")
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.letterSpacing: 1.2
              }
            }

            Row {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(4)

              Button {
                accent: root.accent
                visible: root.openedPlaylist !== ""
                iconText: root.svc && root.svc.playingPlaylist === root.openedPlaylist ? "󰓛" : "󰐊"
                text: root.svc && root.svc.playingPlaylist === root.openedPlaylist ? "Stop playlist" : "Play"
                foreground: root.fg
                bordered: true
                onClicked: root.svc.togglePlaylist(root.openedPlaylist)
              }
              Button {
                accent: root.accent
                id: newButton
                visible: root.openedPlaylist === ""
                iconText: "󰐒"
                text: "New playlist"
                foreground: root.fg
                bordered: true
                onClicked: root.startNewPlaylist()
              }
            }
          }

          TextField {
            accent: root.accent
            id: newPlaylistField
            visible: root.creatingPlaylist && root.openedPlaylist === ""
            width: parent.width
            placeholderText: "Playlist name, then Enter"
            foreground: root.fg
            font.family: root.fontFamily
            onActiveFocusChanged: root.editingText = activeFocus
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                if (text.trim() !== "") root.svc.createPlaylist(text.trim())
                root.creatingPlaylist = false
                event.accepted = true
              } else if (event.key === Qt.Key_Escape) {
                root.creatingPlaylist = false
                event.accepted = true
              }
            }
          }

          Text {
            width: parent.width
            visible: text !== ""
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: root.svc ? root.svc.playlistError : ""
            color: Commons.Color.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          BorderSurface {
            width: parent.width
            height: Style.space(330)
            radius: Style.spacing.labelGap
            color: "transparent"
            borderSpec: Border.controlSpec("normal", root.fg, root.accent)

            Text {
              anchors.centerIn: parent
              width: parent.width - Style.space(32)
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
              visible: root.openedPlaylist === "" ? (root.svc && root.svc.playlists.length === 0)
                : (playlistsView.view !== null && playlistsView.view.tracks.length === 0)
              text: root.openedPlaylist === ""
                ? "No playlists yet.\nPress “New playlist”, then use 󰐒 in the player to add the track that's playing."
                : "This playlist is empty.\nPlay some music and press 󰐒 in the player to add tracks."
              color: Qt.darker(root.fg, 1.5)
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            // The playlists.
            ListView {
              id: playlistList
              anchors.fill: parent
              anchors.margins: Style.space(4)
              visible: root.openedPlaylist === ""
              clip: true
              spacing: Style.space(2)
              boundsBehavior: Flickable.StopAtBounds
              model: root.svc ? root.svc.playlists : []

              delegate: Rectangle {
                id: plRow
                required property var modelData
                readonly property string name: modelData.name
                readonly property bool highlighted: root.svc && root.svc.highlightedPlaylist === name
                readonly property bool isPlaying: root.svc && root.svc.playingPlaylist === name
                readonly property bool renaming: root.renamingPlaylist === name

                width: playlistList.width
                height: Style.space(40)
                radius: Style.spacing.labelGap
                color: plMouse.containsMouse || plRow.hovered ? Style.selectedFillFor(root.fg, root.accent) : "transparent"
                property bool hovered: false

                MouseArea {
                  id: plMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onContainsMouseChanged: plRow.hovered = containsMouse
                  onClicked: if (!plRow.renaming) root.openPlaylist(plRow.name)
                }

                Row {
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(4)
                  anchors.right: plActions.left
                  anchors.rightMargin: Style.space(4)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(6)

                  Button {
                    accent: root.accent
                    anchors.verticalCenter: parent.verticalCenter
                    iconText: plRow.highlighted ? "󰐾" : "󰐽"
                    tooltipText: plRow.highlighted ? "Tracks are added to this playlist" : "Add tracks to this playlist"
                    foreground: plRow.highlighted ? root.accent : root.fg
                    onClicked: root.svc.highlightedPlaylist = plRow.name
                    onHovered: function(h) { plRow.hovered = h || plMouse.containsMouse }
                  }

                  Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Style.space(44)
                    visible: !plRow.renaming
                    spacing: Style.space(1)

                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      text: plRow.name
                      color: plRow.isPlaying ? root.accent : root.fg
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.bold: plRow.highlighted
                    }
                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      text: plRow.modelData.count + (plRow.modelData.count === 1 ? " track" : " tracks")
                        + (plRow.isPlaying ? " · playing" : "")
                      color: Qt.darker(root.fg, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }

                  TextField {
                    accent: root.accent
                    id: renameField
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Style.space(44)
                    visible: plRow.renaming
                    foreground: root.fg
                    font.family: root.fontFamily
                    onVisibleChanged: if (visible) { text = plRow.name; forceActiveFocus(); selectAll() }
                    onActiveFocusChanged: root.editingText = activeFocus
                    Keys.onPressed: function(event) {
                      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        if (text.trim() !== "" && text.trim() !== plRow.name) root.svc.renamePlaylist(plRow.name, text.trim())
                        root.renamingPlaylist = ""
                        event.accepted = true
                      } else if (event.key === Qt.Key_Escape) {
                        root.renamingPlaylist = ""
                        event.accepted = true
                      }
                    }
                  }
                }

                Row {
                  id: plActions
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(4)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(2)

                  Button {
                    accent: root.accent
                    visible: plRow.hovered && !plRow.renaming
                    iconText: "󰏫"
                    tooltipText: "Rename"
                    foreground: root.fg
                    onClicked: root.renamingPlaylist = plRow.name
                    onHovered: function(h) { plRow.hovered = h || plMouse.containsMouse }
                  }
                  Button {
                    accent: root.accent
                    visible: (plRow.hovered || root.confirmDelete === plRow.name) && !plRow.renaming
                    iconText: "󰆴"
                    text: root.confirmDelete === plRow.name ? "Delete?" : ""
                    tooltipText: root.confirmDelete === plRow.name ? "Click again to delete " + plRow.name : "Delete"
                    foreground: root.confirmDelete === plRow.name ? Commons.Color.urgent : root.fg
                    onClicked: {
                      if (root.confirmDelete === plRow.name) {
                        root.confirmDelete = ""
                        root.svc.deletePlaylist(plRow.name)
                      } else {
                        root.confirmDelete = plRow.name
                        confirmDeleteTimer.restart()
                      }
                    }
                    onHovered: function(h) { plRow.hovered = h || plMouse.containsMouse }
                  }
                  Button {
                    accent: root.accent
                    iconText: plRow.isPlaying ? "󰓛" : "󰐊"
                    tooltipText: plRow.isPlaying ? "Stop the playlist and go back to the folder" : "Play " + plRow.name
                    foreground: plRow.isPlaying ? root.accent : root.fg
                    selected: plRow.isPlaying
                    enabled: plRow.isPlaying || plRow.modelData.count > 0
                    opacity: enabled ? 1 : 0.4
                    onClicked: root.svc.togglePlaylist(plRow.name)
                    onHovered: function(h) { plRow.hovered = h || plMouse.containsMouse }
                  }
                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "󰅂"
                    color: Qt.darker(root.fg, 1.6)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }
                }
              }
            }

            // The opened playlist's tracks.
            ListView {
              id: plTrackList
              anchors.fill: parent
              anchors.margins: Style.space(4)
              visible: root.openedPlaylist !== ""
              clip: true
              spacing: Style.space(2)
              boundsBehavior: Flickable.StopAtBounds
              model: playlistsView.view ? playlistsView.view.tracks : []

              delegate: Rectangle {
                id: ptRow
                required property var modelData
                required property int index
                readonly property string path: modelData.path
                readonly property bool isCurrent: root.svc && root.svc.playingPlaylist === root.openedPlaylist
                  && root.svc.index >= 0 && root.svc.tracks[root.svc.index] === path
                property bool hovered: false

                width: plTrackList.width
                height: Style.space(36)
                radius: Style.spacing.labelGap
                color: ptRow.hovered ? Style.selectedFillFor(root.fg, root.accent) : "transparent"
                opacity: modelData.available ? 1 : 0.45

                MouseArea {
                  id: ptMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: ptRow.modelData.available ? Qt.PointingHandCursor : Qt.ArrowCursor
                  onContainsMouseChanged: ptRow.hovered = containsMouse
                  onClicked: if (ptRow.modelData.available) root.svc.playPlaylist(root.openedPlaylist, ptRow.path)
                }

                Row {
                  anchors.left: parent.left
                  anchors.right: ptRemove.left
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(4)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(10)

                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(22)
                    horizontalAlignment: Text.AlignRight
                    textFormat: Text.PlainText
                    text: ptRow.isCurrent ? "󰐊" : String(ptRow.index + 1)
                    color: ptRow.isCurrent ? root.accent : Qt.darker(root.fg, 1.6)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                  Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Style.space(32)
                    spacing: Style.space(1)

                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      text: root.trackTitle(ptRow.path)
                      color: ptRow.isCurrent ? root.accent : root.fg
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.bold: ptRow.isCurrent
                    }
                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      text: ptRow.modelData.available ? root.trackArtist(ptRow.path) : "Not available (drive not connected?)"
                      visible: text !== ""
                      color: Qt.darker(root.fg, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                }

                Button {
                  accent: root.accent
                  id: ptRemove
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(4)
                  anchors.verticalCenter: parent.verticalCenter
                  visible: ptRow.hovered
                  iconText: "󰅖"
                  tooltipText: "Remove from " + root.openedPlaylist
                  foreground: root.fg
                  onClicked: root.svc.removeFromPlaylist(root.openedPlaylist, ptRow.index)
                  onHovered: function(h) { ptRow.hovered = h || ptMouse.containsMouse }
                }
              }
            }
          }
        }

        // ---------------------------------------------------- now playing
        Column {
          id: playerView
          visible: !root.browsing && !root.showingPlaylists
          width: parent.width
          spacing: Style.space(12)

          Row {
            width: parent.width
            spacing: Style.space(14)

            BorderSurface {
              id: artFrame
              width: Style.space(150)
              height: width
              radius: Style.spacing.labelGap
              color: Style.normalFillFor(root.fg, root.accent)
              borderSpec: Border.controlSpec("normal", root.fg, root.accent)

              Image {
                id: art
                anchors.fill: parent
                anchors.margins: Style.space(2)
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                sourceSize.width: 300
                sourceSize.height: 300
                source: root.current && root.current.art ? root.current.art : ""
                visible: status === Image.Ready
                opacity: visible ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: 220 } }
              }

              Text {
                anchors.centerIn: parent
                visible: !art.visible
                text: "󰝚"
                color: Qt.darker(root.fg, 1.4)
                font.family: root.fontFamily
                font.pixelSize: Style.font.displayLarge * 1.6
              }
            }

            Column {
              width: parent.width - artFrame.width - parent.spacing
              anchors.verticalCenter: artFrame.verticalCenter
              spacing: Style.space(4)

              Text {
                textFormat: Text.PlainText
                text: root.svc && root.svc.scanning ? "SCANNING…"
                  : root.current ? "TRACK " + (root.svc.pos + 1) + " OF " + root.svc.tracks.length + (root.svc.shuffle ? " · SHUFFLED" : "")
                  : "NOTHING LOADED"
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.letterSpacing: 1.2
              }
              Text {
                textFormat: Text.PlainText
                width: parent.width
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
                text: root.current ? root.current.title : "Choose a folder on your USB drive"
                color: root.fg
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                font.bold: true
              }
              Text {
                textFormat: Text.PlainText
                width: parent.width
                elide: Text.ElideRight
                visible: text !== ""
                text: root.current ? root.current.artist : ""
                color: Qt.darker(root.fg, 1.2)
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
              Text {
                textFormat: Text.PlainText
                width: parent.width
                elide: Text.ElideRight
                visible: text !== ""
                text: root.current ? root.current.album : ""
                color: Qt.darker(root.fg, 1.6)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.italic: true
              }
              Text {
                textFormat: Text.PlainText
                width: parent.width
                wrapMode: Text.Wrap
                visible: text !== ""
                text: root.svc ? root.svc.lastError : ""
                color: Commons.Color.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }

          Visualizer {
            width: parent.width
            height: Style.space(84)
            levels: root.levels
            wave: root.svc ? root.svc.wave : []
            style: root.svc ? root.svc.visualizerStyle : "bars"
            playing: root.playing
            active: root.opened
            background: Commons.Color.popups.background
            colorAt: root.barColor
            onClicked: {
              if (!root.svc) return
              var all = root.svc.visualizerStyles
              root.svc.editPreference("visualizerStyle", all[(all.indexOf(style) + 1) % all.length])
            }
          }

          // Progress
          Column {
            width: parent.width
            spacing: Style.space(2)

            PanelSlider {
              trackColor: Style.selectedFillFor(root.fg, root.accent)
              fillColor: root.accent
              knobColor: Qt.lighter(root.accent, 1.25)
              id: progress
              bar: root.bar
              width: parent.width
              minimum: 0
              maximum: Math.max(1, root.svc ? root.svc.duration : 1)
              step: 1000
              value: root.svc ? root.svc.position : 0
              enabled: root.current !== null
              onReleased: function(v) { if (root.svc) root.svc.seek(v) }
            }

            Item {
              width: parent.width
              height: elapsed.implicitHeight
              Text {
                id: elapsed
                textFormat: Text.PlainText
                text: root.svc ? root.svc.formatTime(progress.dragging ? progress.liveValue : root.svc.position) : "0:00"
                color: Qt.darker(root.fg, 1.5)
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
              Text {
                anchors.right: parent.right
                textFormat: Text.PlainText
                text: root.svc ? root.svc.formatTime(root.svc.duration) : "0:00"
                color: Qt.darker(root.fg, 1.5)
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }

          // Controls
          Item {
            width: parent.width
            height: controls.implicitHeight

            Row {
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              Button {
                accent: root.accent
                iconText: root.svc && root.svc.shuffle ? "󰒝" : "󰒞"
                tooltipText: root.svc && root.svc.shuffle ? "Shuffle on" : "Shuffle off"
                foreground: root.fg
                selected: root.svc !== null && root.svc.shuffle
                enabled: root.svc !== null
                opacity: enabled ? 1 : 0.4
                onClicked: root.svc.toggleShuffle()
              }
              Button {
                accent: root.accent
                readonly property string mode: root.svc ? root.svc.repeat : "off"
                iconText: mode === "one" ? "󰑘" : mode === "all" ? "󰑖" : "󰑗"
                tooltipText: mode === "one" ? "Repeat this track" : mode === "all" ? "Repeat all" : "Repeat off"
                foreground: root.fg
                selected: mode !== "off"
                enabled: root.svc !== null
                opacity: enabled ? 1 : 0.4
                onClicked: root.svc.cycleRepeat()
              }
              Button {
                accent: root.accent
                iconText: "󰐒"
                tooltipText: root.svc && root.svc.highlightedPlaylist
                  ? "Add this track to " + root.svc.highlightedPlaylist
                  : "Add to a playlist (create one first)"
                foreground: root.fg
                enabled: root.current !== null
                opacity: enabled ? 1 : 0.4
                onClicked: {
                  if (root.svc.highlightedPlaylist) root.svc.addCurrentToPlaylist()
                  else { root.showPlaylists(true); root.startNewPlaylist() }
                }
              }
            }

            Row {
              id: controls
              anchors.horizontalCenter: parent.horizontalCenter
              spacing: Style.space(8)

              Button {
                accent: root.accent
                iconText: "󰒮"
                tooltipText: "Previous"
                foreground: root.fg
                enabled: root.current !== null
                opacity: enabled ? 1 : 0.4
                onClicked: root.svc.previous()
              }
              Button {
                accent: root.accent
                iconText: root.playing ? "󰏤" : "󰐊"
                tooltipText: root.playing ? "Pause" : "Play"
                foreground: root.fg
                bordered: true
                horizontalPadding: Style.spacing.panelGap
                iconSize: Style.font.iconLarge
                enabled: root.hasTracks
                opacity: enabled ? 1 : 0.4
                onClicked: root.svc.togglePlay()
              }
              Button {
                accent: root.accent
                iconText: "󰓛"
                tooltipText: "Stop"
                foreground: root.fg
                enabled: root.playing || (root.svc && root.svc.paused)
                opacity: enabled ? 1 : 0.4
                onClicked: root.svc.stop()
              }
              Button {
                accent: root.accent
                iconText: "󰒭"
                tooltipText: "Next"
                foreground: root.fg
                enabled: root.svc !== null && root.svc.nextTrack !== null
                opacity: enabled ? 1 : 0.4
                onClicked: root.svc.next()
              }
            }

            Row {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(4)
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: !root.svc || root.svc.volume === 0 ? "󰝟" : root.svc.volume < 0.5 ? "󰖀" : "󰕾"
                color: Qt.darker(root.fg, 1.3)
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
              PanelSlider {
                trackColor: Style.selectedFillFor(root.fg, root.accent)
                fillColor: root.accent
                knobColor: Qt.lighter(root.accent, 1.25)
                anchors.verticalCenter: parent.verticalCenter
                bar: root.bar
                width: Style.space(60)
                minimum: 0
                maximum: 1
                step: 0.05
                value: root.svc ? root.svc.volume : 0.8
                onMoved: function(v) { if (root.svc) root.svc.setVolume(v) }
              }
            }
          }

          // Crossfade length
          Item {
            width: parent.width
            height: Math.max(fadeSlider.implicitHeight, fadeLabel.implicitHeight)

            readonly property real seconds: root.svc ? root.svc.crossfadeMs / 1000 : 5

            Text {
              id: fadeLabel
              anchors.left: parent.left
              anchors.leftMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: "CROSSFADE"
              color: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.letterSpacing: 1.2
            }

            PanelSlider {
              trackColor: Style.selectedFillFor(root.fg, root.accent)
              fillColor: root.accent
              knobColor: Qt.lighter(root.accent, 1.25)
              id: fadeSlider
              anchors.left: fadeLabel.right
              anchors.leftMargin: Style.space(12)
              anchors.right: fadeValue.left
              anchors.rightMargin: Style.space(12)
              anchors.verticalCenter: parent.verticalCenter
              bar: root.bar
              minimum: 0
              maximum: root.svc ? root.svc.maxCrossfadeMs / 1000 : 12
              step: 1
              integer: true
              value: parent.seconds
              onMoved: function(v) { if (root.svc) root.svc.editPreference("crossfadeSec", v) }
            }

            Text {
              id: fadeValue
              anchors.right: parent.right
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(34)
              horizontalAlignment: Text.AlignRight
              textFormat: Text.PlainText
              readonly property real shown: fadeSlider.dragging ? Math.round(fadeSlider.liveValue) : parent.seconds
              text: shown === 0 ? "Off" : shown + " s"
              color: Qt.darker(root.fg, 1.3)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          // Silence skipping / loudness levelling
          Row {
            x: Style.space(8)
            spacing: Style.space(20)

            Repeater {
              model: [
                { label: "SKIP SILENCE", key: "skipSilence",
                  tip: "Start where the music starts and move on where it ends" },
                { label: "LEVEL VOLUME", key: "levelLoudness",
                  tip: "Play every track at about the same loudness" }
              ]

              Row {
                id: optionRow
                required property var modelData
                readonly property bool on: root.svc ? root.svc[modelData.key] : false
                spacing: Style.space(8)

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: optionRow.modelData.label
                  color: root.accent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.letterSpacing: 1.2
                }
                ToggleSwitch {
                  anchors.verticalCenter: parent.verticalCenter
                  checked: optionRow.on
                  foreground: root.fg
                  accent: root.accent
                  onToggled: if (root.svc) root.svc.editPreference(optionRow.modelData.key, !optionRow.on)
                }
              }
            }
          }

          PanelSeparator {
            foreground: root.fg
            visible: root.hasTracks
          }

          // Previous track
          Repeater {
            model: root.hasTracks ? [
              { label: "PREVIOUS", icon: "󰒮", track: root.svc.previousTrack }
            ] : []

            Rectangle {
              id: neighbour
              required property var modelData
              readonly property var track: modelData.track

              width: playerView.width
              height: neighbourRow.implicitHeight + Style.space(10)
              radius: Style.spacing.labelGap
              color: neighbourMouse.containsMouse && track ? Style.selectedFillFor(root.fg, root.accent) : "transparent"

              Row {
                id: neighbourRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: Style.space(8)
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(10)

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(18)
                  horizontalAlignment: Text.AlignHCenter
                  text: neighbour.modelData.icon
                  color: Qt.darker(root.fg, 1.4)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }

                Column {
                  width: parent.width - Style.space(28)
                  spacing: Style.space(1)

                  Text {
                    textFormat: Text.PlainText
                    text: neighbour.modelData.label
                    color: root.accent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.letterSpacing: 1.2
                  }
                  Text {
                    textFormat: Text.PlainText
                    width: parent.width
                    elide: Text.ElideRight
                    text: neighbour.track ? neighbour.track.title : "Start of folder"
                    color: neighbour.track ? root.fg : Qt.darker(root.fg, 1.6)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: neighbour.track !== null
                  }
                  Text {
                    textFormat: Text.PlainText
                    width: parent.width
                    elide: Text.ElideRight
                    visible: text !== ""
                    text: neighbour.track ? neighbour.track.artist : ""
                    color: Qt.darker(root.fg, 1.4)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }
              }

              MouseArea {
                id: neighbourMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: neighbour.track ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: if (neighbour.track) root.svc.play(neighbour.track.index)
              }
            }
          }

          // Up next: every remaining track in the folder, scrollable.
          Item {
            id: upNext
            readonly property int remaining: root.hasTracks ? Math.max(0, root.svc.order.length - root.svc.pos - 1) : 0
            readonly property real rowH: Style.space(34)
            readonly property int visibleRows: 6

            visible: root.hasTracks
            width: playerView.width
            height: upNextHeader.height + Style.space(4)
              + (remaining > 0 ? Math.min(remaining, visibleRows) * rowH : rowH)

            Row {
              id: upNextHeader
              x: Style.space(8)
              spacing: Style.space(10)

              Text {
                width: Style.space(18)
                horizontalAlignment: Text.AlignHCenter
                text: "󰒭"
                color: Qt.darker(root.fg, 1.4)
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: upNext.remaining > 0 ? "UP NEXT · " + upNext.remaining : "UP NEXT"
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.letterSpacing: 1.2
              }
            }

            Text {
              visible: upNext.remaining === 0
              anchors.top: upNextHeader.bottom
              anchors.topMargin: Style.space(4)
              x: Style.space(36)
              height: upNext.rowH
              verticalAlignment: Text.AlignVCenter
              textFormat: Text.PlainText
              text: root.svc && root.svc.repeat === "all" ? "Then back to the start" : "End of folder"
              color: Qt.darker(root.fg, 1.6)
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            ListView {
              id: queueList
              anchors.top: upNextHeader.bottom
              anchors.topMargin: Style.space(4)
              anchors.bottom: parent.bottom
              width: parent.width
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              model: upNext.remaining

              // Back to the top whenever the playing track or the order changes.
              Connections {
                target: root.svc
                function onIndexChanged() { queueList.positionViewAtBeginning() }
                function onOrderChanged() { queueList.positionViewAtBeginning() }
              }

              delegate: Rectangle {
                id: queueRow
                required property int index
                readonly property int trackIndex: root.svc.trackAtPos(root.svc.pos + 1 + index)
                readonly property var track: root.svc.infoAt(trackIndex)

                width: queueList.width
                height: upNext.rowH
                radius: Style.spacing.labelGap
                color: queueMouse.containsMouse ? Style.selectedFillFor(root.fg, root.accent) : "transparent"

                // A rolling drum rather than a flat list: each row's place in
                // the list is mapped onto a cylinder turning away from the
                // viewer, so rows further down are foreshortened, closer
                // together and dimmer, and roll out of sight at the bottom
                // (and curl away at the top while scrolling). Computed from
                // the layout position, so the layout itself is untouched.
                readonly property real arc: 1.15     // radians of drum in view
                readonly property real centre: y - queueList.contentY + height / 2
                readonly property real angle: Math.max(-Math.PI / 2, Math.min(Math.PI / 2, centre / queueList.height * arc))
                readonly property real facing: Math.cos(angle)
                opacity: Math.pow(facing, 1.6)
                transform: [
                  Scale {
                    origin.x: queueRow.width / 2
                    origin.y: queueRow.height / 2
                    xScale: 0.92 + 0.08 * queueRow.facing
                    yScale: Math.max(0.05, queueRow.facing)
                  },
                  Translate { y: queueList.height / Math.sin(queueRow.arc) * Math.sin(queueRow.angle) - queueRow.centre }
                ]

                onTrackIndexChanged: root.svc.requestMeta(trackIndex)
                Component.onCompleted: root.svc.requestMeta(trackIndex)

                Row {
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(10)

                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(18)
                    horizontalAlignment: Text.AlignHCenter
                    textFormat: Text.PlainText
                    text: String(queueRow.index + 1)
                    color: Qt.darker(root.fg, 1.6)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }

                  Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Style.space(28)
                    spacing: Style.space(1)

                    Text {
                      textFormat: Text.PlainText
                      width: parent.width
                      elide: Text.ElideRight
                      text: queueRow.track ? queueRow.track.title : ""
                      color: root.fg
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.bold: queueRow.index === 0
                    }
                    Text {
                      textFormat: Text.PlainText
                      width: parent.width
                      elide: Text.ElideRight
                      visible: text !== ""
                      text: queueRow.track ? queueRow.track.artist : ""
                      color: Qt.darker(root.fg, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                }

                MouseArea {
                  id: queueMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.svc.play(queueRow.trackIndex)
                }
              }
            }
          }
        }
      }
    }
  }
}
