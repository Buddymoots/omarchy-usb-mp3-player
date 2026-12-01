# USB MP3 Player for Omarchy

A bar widget and player for mp3s anywhere on your system: a USB drive, an
external disk, `~/Music` or any other folder. Pick a folder (or search) and it
plays everything in it, recursively and in order, with artwork, the previous
and upcoming tracks, crossfades, silence skipping, loudness levelling and a
visualizer coloured by the album art.

It starts out browsing your USB drives, since that's where it began, but
it isn't limited to them: the folder browser goes anywhere on the file system,
and setting `rootPath` (see [Settings](#settings)) makes any folder the
starting point and the scope of search.

![USB MP3 Player](preview.png)

## Install

```bash
omarchy plugin add https://github.com/Buddymoots/omarchy-usb-mp3-player.git --enable
```

It appears on the right of the bar (move it with `omarchy bar move io.github.buddymoots.usb-mp3-player --section left|center|right`).
Click it, pick a folder (or search), and it starts playing. To start from your
own music folder instead of your USB drives, set **Browse folder** in Omarchy's
settings for the widget (or `"rootPath": "/home/you/Music"` on its
`shell.json` entry).

## Requirements

`ffmpeg` (ffmpeg/ffprobe), `jq`, `python3` (standard library, plus PyGObject
for the MPRIS media-key support),
`qt6-multimedia`, and `setpriv`/`nice` (util-linux/coreutils) for the
background helpers, and `udisksctl`, `findmnt`, `lsblk` and `fuser` for the
eject button. No privileges are needed: everything runs as you, reads
only the folders you browse or search (by default the drives mounted under
`/run/media/$USER`; open a USB drive in the file manager once to mount it),
and writes only to `~/.cache/usb-player`, `~/.local/state/usb-player` and
`~/.local/share/usb-player` (playlists and play history).

Titles, artists and artwork come from the mp3 tags when present. Search works
on folder and file names (fast on libraries of 200k+ tracks), so it suits
libraries organised as `Artist - Album/NN. Artist - Title.mp3`.

## Features

- Bar widget: 󰎆 glyph, mini spectrum and the track title (scrolling when it is too long).
  A thin progress line under the title shows how far through the track you
  are (in the artwork colour; hidden while the popup is open).
  Left click opens the player, middle click plays/pauses, scroll skips tracks.
- Popup: folder browser (starting at `rootPath`, your USB drives by default, with
  Up going anywhere on the file system), artwork, title/artist/album,
  a spectrum visualizer of the playing track, seek and volume, shuffle, repeat,
  prev/play/stop/next, the previous track, and a scrollable "Up next" queue of
  every remaining track (click any of them to jump to it), drawn as a rolling
  drum: rows further down are foreshortened, closer together and dimmer, and
  roll out of sight over the bottom (and curl away at the top as you scroll).
- Safe removal: **Stop** lets go of every file the player has open on the
  drive (both crossfade decks, the visualizer and the tag/loudness scans), so
  the drive can be unmounted or unplugged; Play loads the track again. The
  end of a folder stops the same way. After a restart the player holds your
  spot without opening any file until you press play.
- Eject: the  button in the popup header (shown when the folder is on a
  removable drive under `/run/media/$USER`) stops playback, releases the
  drive, flushes buffers, unmounts it and powers it off (`bin/eject`, via
  udisks). If another program still has files open on it, it says which one.
  Internal disks and other mounts are never touched. Plugging the drive back
  in and opening the popup comes back to the same spot.
- Popup keys: Esc closes (in the search field it clears the search first),
  Space or Enter plays/pauses, ←/→ previous/next, ↑/↓ volume, `s` shuffle,
  `r` repeat, `/` or `f` search, Tab moves to the next bar panel.
- Search: the 󰍉 button (or typing in the folder browser) searches every
  mp3 under `rootPath` (by default every mounted USB drive; set it to `~` or
  `~/Music` to search local music) by artist, album or song, matching words in any
  order and ignoring case, accents and punctuation. Results are albums
  (`cd1/`, `cd2/` folders grouped) and tracks; ↑/↓ and Enter, or click. A
  track plays its album starting from that track. The index of file paths
  (`bin/index`, about 4 s for 200k tracks once the drive is cached) lives in
  `~/.cache/usb-player/index.tsv` and is rebuilt when it is a day old or the
  folders directly under `rootPath` change (e.g. a drive is plugged in);
  `omarchy-shell usbplayer reindex` forces it.
- Play history and Surprise me: every track you actually listen to (half of
  it, or four minutes, whichever comes first; skipping and seeking don't
  count) is logged in `~/.local/share/usb-player/history.tsv`. The wand button
  in the popup header picks a random album from the drive-wide search index
  that you've never played a track from, and plays it ("Surprise: … · 9,284
  albums still unplayed"). Albums are folders of 3 to 60 tracks (`cd1/`,
  `cd2/` folded in, as in search), so loose singles and mix dumps are skipped.
- Media keys (MPRIS): the player publishes itself on the session bus as an
  MPRIS media player (`org.mpris.MediaPlayer2.usbmp3player`, via `bin/mpris`),
  so your keyboard's play/pause, next and previous keys (Omarchy binds them to
  its media service, which drives the active MPRIS player), Omarchy's media
  controls and on-screen display, lock screens, Bluetooth headset buttons and
  `playerctl` all work with it. It reports the track, artist, album, artwork,
  length and position, and accepts play, pause, stop, next, previous, seeking,
  volume, shuffle and repeat; "raise" opens the popup.
- Playlists: the playlists button in the popup header opens the Playlists
  view: create, rename and delete playlists, and pick the **highlighted** one
  (the dot), which the + button beside shuffle and repeat adds the playing
  track to. Open a playlist to see its tracks, remove tracks, or click one to
  play the playlist from there. Each playlist's ▶/■ toggles playing it: on
  saves your place in the folder and switches to the playlist (shuffle and
  repeat apply); off goes back to that place, still playing if it was.
  Opening a folder or a search result also leaves the playlist. Tracks on a
  drive that isn't connected are skipped (and kept in the playlist). Playlists
  are standard `.m3u8` files in `~/.local/share/usb-player/playlists`, so other
  players can open them; playlist mode and the highlighted playlist survive
  restarts.
- Shuffle: turning it on keeps what has already played as history and shuffles
  the rest; turning it off carries on in folder order from the current track.
  It stays on for folders opened afterwards, and across restarts.
- Repeat: click to cycle off → all (wraps from the last track in the play order
  back to the first) → one (replays the current track; Next still skips).
- Crossfade: the next track starts 5 s (by default) before the current one ends and the two
  fade into each other (equal-power curve, so the level doesn't dip). Skipping
  or picking a track uses a short 0.6 s fade instead of a hard cut. Set the
  overlap (Off to 12 s) with the CROSSFADE slider in the popup or
  `omarchy-shell usbplayer crossfade <seconds>`.
- Skip silence: each track is measured once (`bin/analyse`: ffmpeg
  silencedetect at -45 dBFS, cached in `~/.cache/usb-player/analysis`).
  Playback starts where the music starts (lead-ins up to 10 s), and the
  crossfade, or with crossfade off a straight cut, starts where the music
  ends, not where the file does.
- Level volume: the same pass measures loudness (EBU R128) and each track is
  played at about -12 LUFS. Qt can't go above full volume, so quiet tracks are
  only raised as far as the volume setting leaves room; loud ones are turned
  down. The playing and next tracks are measured in the background (about 1 s
  each), and a level that arrives mid-track eases in over 1.5 s.
- Preferences (crossfade length, skip silence, level volume, browse folder)
  live inline on the widget's entry in `~/.config/omarchy/shell.json`, like
  every Omarchy setting, and are declared in the manifest schema so Omarchy's
  settings can edit them:
  `{"id": "io.github.buddymoots.usb-mp3-player", "crossfadeSec": 5, "skipSilence": true, "levelLoudness": true, "rootPath": ""}`.
  The popup and the IPC commands write changes back there.
- Playback state (volume, shuffle, repeat, and the folder, track, position
  and shuffled order) is saved in `~/.local/state/usb-player/settings.json`
  and restored on restart. A restart comes back paused at that spot; press
  play to carry on. If the folder isn't there yet (a drive not mounted), the spot is kept and
  tried again when the popup is opened.
- Visualizer styles (click the visualizer to cycle, or set `visualizerStyle`):
  - **bars**: bars with a faded reflection.
  - **scope**: a single-line oscilloscope of the waveform itself (a ~23 ms
    slice from `bin/spectrum`, triggered on a rising zero crossing so it holds
    still, auto-gained), drawn as a glowing line in the artwork colours.
  - **matrix**: an LED dot-matrix display; columns of round dots light from
    the bottom, with a peak dot per column that hangs, then falls.
  - **dots**: a ring of ~500 dots seen from just above, turning faster with
    the bass; each slice of the ring is a band whose dots rise with it.
  - **helix**: two strands of dots twisting round a horizontal axis like DNA,
    bass on the left to treble on the right, swelling where the music is loud.
  - **stars**: a starfield flown through faster as the music gets louder;
    bass hits fire bursts of stars, each coloured by the band that launched it.
  - **cloud**: the spectrum over time as a 3D point cloud, newest in front,
    older rows receding, swaying round.
  - **vector**: the same landscape as a wireframe with hidden lines removed.

  All but bars are drawn on a Canvas at 30 fps, only while the popup is open
  and something is playing.
- Artwork colours across the popup: its accent (captions such as TRACK 3 OF
  12 and UP NEXT, the progress, volume and crossfade sliders, selected
  buttons, switches, text fields, list borders and the popup's own border)
  follows the album art, blending over when the album changes. Tracks without
  artwork, or covers without real colour, use your theme's accent. Turn it off
  with **Artwork colours** in the widget's settings (`artworkColours`).
- Visualizer colours come from the artwork: the most vivid colour on the cover
  sweeping into the most vivid one of a different hue, adjusted to stand out in
  dark and light themes, blending over when the album changes. Covers without
  real colour, or no artwork, use the theme accent.
- Artwork: embedded ID3 picture, otherwise the best image in the track's folder,
  matched case-insensitively (front/cover/folder, `*front*`, `Album (f).jpg`,
  `AlbumArt_*_Large.jpg`, an image named after the album; back covers are never
  used, disc and booklet scans only as a last resort). For `cd1/`, `cd2/` folders
  the parent folder's front cover is used. Extracted art is cached in
  `~/.cache/usb-player`.

The visualizer analyses the mp3 itself (`bin/spectrum`: ffmpeg decode + FFT into
32 log-spaced bands, plus a short waveform slice for the oscilloscope), running about a second ahead of playback and indexed by
playback position, so it shows only this track and stays in sync across
seeks and pauses.

## Settings

Set in Omarchy's settings for the widget, or inline on its entry in
`~/.config/omarchy/shell.json`; the popup's controls write there too:

| Key | Default | |
|---|---|---|
| `rootPath` | empty (`/run/media/$USER`) | where the folder browser starts and what search covers; any folder, e.g. `/home/you/Music` |
| `crossfadeSec` | `5` | overlap between tracks, 0 to 12 (0 = off) |
| `skipSilence` | `true` | skip silence at the start and end of tracks |
| `levelLoudness` | `true` | play tracks at about the same loudness |
| `artworkColours` | `true` | colour the popup from the album art |
| `visualizerStyle` | `bars` | `bars`, `scope`, `matrix`, `dots`, `helix`, `stars`, `cloud` or `vector` |

## Keybindings / scripting

```bash
omarchy-shell usbplayer toggle | next | previous | stop | eject | shuffle
omarchy-shell usbplayer surprise                      # play a random album you haven't played
omarchy-shell usbplayer history                       # JSON: play counts and recent plays
omarchy-shell usbplayer mpris                         # JSON: the state last sent to media clients
omarchy-shell usbplayer playlists                     # JSON: playlists, highlighted, playing
omarchy-shell usbplayer playlistCreate "Road Trip" | playlistHighlight "Road Trip"
omarchy-shell usbplayer playlistAdd                   # the playing track into the highlighted playlist
omarchy-shell usbplayer playlistPlay "Road Trip" | playlistStop
omarchy-shell usbplayer visualizer bars | scope | matrix | dots | helix | stars | cloud | vector | cycle
omarchy-shell usbplayer repeat off | all | one | cycle
omarchy-shell usbplayer crossfade 5
omarchy-shell usbplayer skipSilence true|false
omarchy-shell usbplayer levelLoudness true|false
omarchy-shell usbplayer volume 60          # percent
omarchy-shell usbplayer search "zz top"    # then: results, playResult 0
omarchy-shell shell summon io.github.buddymoots.usb-mp3-player '{}'   # open the popup
omarchy-shell shell hide io.github.buddymoots.usb-mp3-player           # close it
omarchy-shell io.github.buddymoots.usb-mp3-player toggle | search "text" | playlists
omarchy-shell usbplayer open "$HOME/Music/Some Album"   # any folder
omarchy-shell usbplayer status
```

## Removal

```bash
omarchy plugin remove io.github.buddymoots.usb-mp3-player
rm -rf ~/.local/state/usb-player ~/.cache/usb-player   # optional: playback state and cache
rm -rf ~/.local/share/usb-player                       # optional: your playlists and play history
```

## Development

The plugin is developed in place, as the Omarchy plugin guide describes:
edit the files in `~/.config/omarchy/plugins/io.github.buddymoots.usb-mp3-player/`. The shell
notices saved changes and reloads the plugin, but in practice it can keep the
old QML (the bar widget did here), and the playback service is `keepLoaded`
so it never reloads on its own. After changing QML, run
`omarchy restart shell`; a restart comes back paused where you were.

Checks:

```bash
omarchy plugin validate ~/.config/omarchy/plugins/io.github.buddymoots.usb-mp3-player
qmllint -I "$OMARCHY_PATH/shell" BarWidget.qml Panel.qml Service.qml
qs log -p "$OMARCHY_PATH/shell" --tail 100
```

## License

MIT, see [LICENSE](LICENSE).
