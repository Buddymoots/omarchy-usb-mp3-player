import QtQuick
import qs.Commons

// The popup's visualizer: bars, or one of two 3D scenes drawn on a Canvas
// from the same spectrum, coloured with the artwork palette.
//   scope  a single-line oscilloscope of the waveform itself, glowing
//   matrix an LED dot-matrix display with peak dots that hang, then fall
//   dots   a ring of dots seen from just above, turning (faster with bass)
//   helix  two strands of dots twisting round a horizontal axis, swelling
//          with the bands from bass (left) to treble (right)
//   stars  a starfield flown through faster as the music gets louder, bass
//          hits firing bursts of stars coloured by the band that launched them
//   cloud  the vector landscape as a point cloud
//   vector the spectrum over time as a swaying 3D wireframe landscape
Item {
  id: viz

  property var levels: []
  property var wave: []                // oscilloscope slice, -1..1
  property string style: "bars"
  property bool playing: false
  property bool active: true           // false while the popup is closed
  property color background: "black"   // what the scene is drawn over
  property var colorAt: function(i, n) { return "white" }
  signal clicked()

  readonly property int barTotal: viz.levels.length || 1
  readonly property real slotW: width / barTotal
  readonly property real floorY: height * 0.74


  // Bars rising from a baseline with a faded reflection.
  Repeater {
    model: viz.style === "bars" ? viz.levels.length : 0

    Item {
      id: vizBar
      required property int index
      readonly property color tint: viz.colorAt(index, viz.barTotal)
      readonly property real level: viz.levels[index] || 0
      readonly property real barH: Math.max(Style.space(2), viz.floorY * level)
      x: index * viz.slotW + viz.slotW * 0.18
      width: viz.slotW * 0.64
      height: viz.height

      Rectangle {
        id: barRect
        width: parent.width
        height: parent.barH
        y: viz.floorY - height
        radius: Math.min(width / 2, Style.space(3))
        gradient: Gradient {
          GradientStop { position: 0.0; color: Qt.lighter(vizBar.tint, 1.3) }
          GradientStop { position: 1.0; color: vizBar.tint }
        }
        Behavior on height { NumberAnimation { duration: 60; easing.type: Easing.OutQuad } }
      }

      Rectangle {
        width: parent.width
        height: barRect.height * 0.32
        y: viz.floorY + Style.space(2)
        radius: barRect.radius
        opacity: 0.22
        gradient: Gradient {
          GradientStop { position: 0.0; color: vizBar.tint }
          GradientStop { position: 1.0; color: "transparent" }
        }
      }
    }
  }

  Canvas {
    id: scene
    anchors.fill: parent
    visible: viz.style !== "bars"
    renderStrategy: Canvas.Cooperative

    property real spin: 0          // ring rotation, radians
    property real sway: 0          // terrain yaw phase
    property var history: []       // terrain rows, newest first
    property real lastTick: 0
    property real energy: 0
    property var peaks: []         // matrix: peak level per band
    property var peakHeld: []      // matrix: seconds each peak still hangs
    property var stars: []         // stars: {x, y, z, band}
    property real lastBass: 0
    readonly property int rows: 18
    readonly property bool animating: visible && viz.active
      && (viz.playing || energy > 0.003)

    // The artwork colours, sampled once per frame.
    function palette(n) {
      var out = new Array(n)
      for (var i = 0; i < n; i++) out[i] = viz.colorAt(i, n)
      return out
    }

    function rgba(c, a) {
      return "rgba(" + Math.round(c.r * 255) + "," + Math.round(c.g * 255) + ","
        + Math.round(c.b * 255) + "," + a.toFixed(3) + ")"
    }

    function tick() {
      var now = Date.now()
      var dt = lastTick ? Math.min(0.1, (now - lastTick) / 1000) : 0.033
      lastTick = now
      var l = viz.levels || []
      var bass = 0, all = 0
      for (var i = 0; i < l.length; i++) { all += l[i]; if (i < 5) bass += l[i] }
      energy = l.length ? all / l.length : 0
      bass = bass / 5
      // Steady drift, kicked along by the bass.
      spin += dt * (0.35 + bass * 2.4)
      sway += dt * 0.35
      var h = history.slice(0, rows - 1)
      h.unshift(l.slice())
      history = h
      if (style === "matrix") stepPeaks(l, dt)
      if (style === "stars") stepStars(l, dt, bass)
      lastBass = bass
      requestPaint()
    }

    onAnimatingChanged: {
      lastTick = 0
      if (!animating) requestPaint()
    }
    onStyleChanged: {
      peaks = []
      peakHeld = []
      stars = []
      requestPaint()
    }
    readonly property string style: viz.style

    Timer {
      interval: 33
      repeat: true
      running: scene.animating
      onTriggered: scene.tick()
    }

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      if (style === "dots") paintDots(ctx)
      else if (style === "scope") paintScope(ctx)
      else if (style === "helix") paintHelix(ctx)
      else if (style === "matrix") paintMatrix(ctx)
      else if (style === "stars") paintStars(ctx)
      else if (style === "cloud") paintCloud(ctx)
      else if (style === "vector") paintVector(ctx)
    }

    // A ring of dots seen from just above its plane, turning; each
    // slice of the ring is a band (mirrored, so the two halves meet)
    // and its dots rise with that band's level.
    function paintDots(ctx) {
      var l = viz.levels || []
      var n = l.length || 32
      var cols = palette(n)
      var W = width, H = height
      var cx = W / 2, cy = H * 0.6
      var R = W * 0.42
      var elev = 0.14                     // viewing angle above the plane
      var se = Math.sin(elev), ce = Math.cos(elev)
      var rings = 6, perRing = 80
      // Colour strings per band and brightness step, built once per frame
      // rather than once per dot.
      var styles = {}
      var lift = H * 0.62
      for (var k = 0; k < rings; k++) {
        var rr = R * (0.45 + 0.55 * k / (rings - 1))
        var ringLift = 0.55 + 0.45 * (1 - k / (rings - 1))
        for (var j = 0; j < perRing; j++) {
          var t = j / perRing
          var band = Math.min(n - 1, Math.floor((t < 0.5 ? t * 2 : (1 - t) * 2) * n))
          var lv = l[band] || 0
          var a = t * Math.PI * 2 + spin
          var x = Math.cos(a) * rr
          var z = Math.sin(a) * rr
          var y = -lv * lift * ringLift
          var sy = z * se + y * ce
          var depth = (z / R + 1) / 2         // 0 far, 1 near
          var f = 0.82 + 0.3 * depth          // light perspective
          var size = 1 + 1.6 * depth + 1.2 * lv
          var step = Math.round((0.25 + 0.75 * depth * (0.5 + 0.5 * Math.min(1, lv * 2 + 0.2))) * 10)
          var key = band * 16 + step
          var fill = styles[key]
          if (fill === undefined) fill = styles[key] = rgba(cols[band], step / 10)
          ctx.fillStyle = fill
          ctx.fillRect(cx + x * f - size / 2, cy + sy * f - size / 2, size, size)
        }
      }
    }

    // Two strands of dots twisting round a horizontal axis (a double
    // helix), turning with the shared spin. Left to right is bass to
    // treble; the helix swells where its band is loud. Faint rungs join
    // the strands, and dots are drawn far to near so they overlap right.
    function paintHelix(ctx) {
      var l = viz.levels || []
      var n = l.length || 32
      var cols = palette(n)
      var W = width, H = height
      var cy = H / 2
      var left = W * 0.04, span = W * 0.92
      var columns = 72, turns = 2.5
      var base = H * 0.1, swell = H * 0.3
      var camera = H * 3
      var dots = []
      var strands = [[], []]
      for (var c = 0; c < columns; c++) {
        var t = c / (columns - 1)
        var pos = t * (n - 1)
        var b0 = Math.floor(pos), b1 = Math.min(n - 1, b0 + 1), fr = pos - b0
        var lv = (l[b0] || 0) * (1 - fr) + (l[b1] || 0) * fr
        var band = Math.round(pos)
        var r = base + lv * swell
        var a = t * turns * Math.PI * 2 + spin
        var x = left + t * span
        for (var k = 0; k < 2; k++) {
          var th = a + k * Math.PI
          var y3 = Math.cos(th) * r, z3 = Math.sin(th) * r
          var f = camera / (camera - z3)
          var d = { x: x, y: cy + y3 * f, z: z3, r: r, band: band, lv: lv, rung: false }
          dots.push(d)
          strands[k].push(d)
        }
        // Rungs: a few small dots across between the strands.
        if (c % 4 === 2) {
          var p0 = strands[0][c], p1 = strands[1][c]
          for (var m = 1; m <= 3; m++) {
            var u = m / 4
            dots.push({ x: x, y: p0.y + (p1.y - p0.y) * u, z: p0.z + (p1.z - p0.z) * u,
              r: r, band: band, lv: lv, rung: true })
          }
        }
      }
      dots.sort(function(p, q) { return p.z - q.z })
      var styles = {}
      for (var i = 0; i < dots.length; i++) {
        var p = dots[i]
        var depth = p.r > 0 ? (p.z / p.r + 1) / 2 : 0.5    // 0 far, 1 near
        var size = (p.rung ? 0.7 : 1.1) + (p.rung ? 0.6 : 1.6) * depth + 1.1 * p.lv
        var step = Math.round((p.rung ? 0.12 + 0.25 * depth : 0.3 + 0.7 * depth) * 10)
        var key = p.band * 16 + step
        var fill = styles[key]
        if (fill === undefined) fill = styles[key] = rgba(cols[p.band], step / 10)
        ctx.fillStyle = fill
        ctx.beginPath()
        ctx.arc(p.x, p.y, size, 0, Math.PI * 2)
        ctx.fill()
      }
    }

    // The spectrum over time as a wireframe landscape: newest row in
    // front, older rows receding, each row hiding what's behind it,
    // the whole surface swaying round in 3D.
    // Projects terrain row r (history[r]) at `columns` points across:
    // [screenX, screenY, groundY, scale, level, band] per point. Rows are
    // spaced in depth, and the whole surface yaws to and fro (sway).
    function terrainRow(r, columns) {
      var row = history[r] || []
      var n = row.length || 32
      var W = width, H = height
      var yaw = Math.sin(sway) * 0.4
      var cy = Math.cos(yaw), sy = Math.sin(yaw)
      var span = W * 0.46, depthStep = W * 0.04, lift = H * 0.6
      var camera = W * 1.1, horizon = H * 0.02, ground = H * 1.12
      // Turned to either side, the nearest point still sits on the ground
      // line: depth is measured from the closest the surface can come.
      var nearest = -span * Math.sin(0.4)
      var zRow = r * depthStep - (rows * depthStep) / 2
      var pts = []
      for (var i = 0; i < columns; i++) {
        var t = i / (columns - 1)
        var pos = t * (n - 1)
        var b0 = Math.floor(pos), b1 = Math.min(n - 1, b0 + 1), fr = pos - b0
        var lv = (row[b0] || 0) * (1 - fr) + (row[b1] || 0) * fr
        var x = (t * 2 - 1) * span
        // Yaw around the vertical axis through the middle.
        var xr = x * cy - zRow * sy
        var zr = x * sy + zRow * cy + (rows * depthStep) / 2 - nearest
        var f = camera / (camera + zr * 1.6)
        var base = horizon + (ground - horizon) * f
        pts.push([W / 2 + xr * f, base - lv * lift * f, base, f, lv, Math.round(pos)])
      }
      return pts
    }

    // The spectrum over time as a wireframe landscape: newest row in
    // front, older rows receding, each row hiding what's behind it.
    function paintVector(ctx) {
      var h = history
      if (!h.length) return
      var n = h[0].length || 32
      var cols = palette(n)
      var W = width
      var grad = ctx.createLinearGradient(0, 0, W, 0)
      grad.addColorStop(0, rgba(cols[0], 1))
      grad.addColorStop(1, rgba(cols[n - 1], 1))
      for (var r = h.length - 1; r >= 0; r--) {
        var pts = terrainRow(r, n)
        // Fill under the line in the popup colour to hide rows behind.
        ctx.beginPath()
        ctx.moveTo(pts[0][0], pts[0][2])
        for (var a = 0; a < pts.length; a++) ctx.lineTo(pts[a][0], pts[a][1])
        ctx.lineTo(pts[pts.length - 1][0], pts[pts.length - 1][2])
        ctx.closePath()
        ctx.fillStyle = rgba(viz.background, 1)
        ctx.fill()
        ctx.beginPath()
        ctx.moveTo(pts[0][0], pts[0][1])
        for (var b = 1; b < pts.length; b++) ctx.lineTo(pts[b][0], pts[b][1])
        ctx.globalAlpha = 0.25 + 0.75 * Math.pow(1 - r / rows, 1.4)
        ctx.strokeStyle = grad
        ctx.lineWidth = r === 0 ? 1.6 : 1
        ctx.stroke()
        ctx.globalAlpha = 1
      }
    }

    // The same landscape as a cloud of points: denser across than the
    // wireframe, fading and shrinking into the distance, no hidden lines.
    function paintCloud(ctx) {
      var h = history
      if (!h.length) return
      var n = h[0].length || 32
      var cols = palette(n)
      var styles = {}
      for (var r = h.length - 1; r >= 0; r--) {
        var pts = terrainRow(r, 48)
        var fade = 0.2 + 0.8 * Math.pow(1 - r / rows, 1.3)
        for (var i = 0; i < pts.length; i++) {
          var p = pts[i]
          var step = Math.round(fade * Math.min(1, 0.6 + p[4]) * 10)
          var key = p[5] * 16 + step
          var fill = styles[key]
          if (fill === undefined) fill = styles[key] = rgba(cols[p[5]], step / 10)
          var size = (1.1 + 2 * p[4]) * p[3] + 0.6
          ctx.fillStyle = fill
          ctx.fillRect(p[0] - size / 2, p[1] - size / 2, size, size)
        }
      }
    }

    // A single-line oscilloscope: the waveform slice across the width,
    // drawn twice (wide and faint, then a thin bright core) for a phosphor
    // glow, coloured across with the artwork palette.
    function paintScope(ctx) {
      var w = viz.wave || []
      var W = width, H = height, mid = H / 2
      var amp = H * 0.42
      var cols = palette(8)
      var grad = ctx.createLinearGradient(0, 0, W, 0)
      for (var c = 0; c < cols.length; c++) grad.addColorStop(c / (cols.length - 1), rgba(cols[c], 1))
      // Faint centre line, like a graticule.
      ctx.fillStyle = rgba(cols[3], 0.08)
      ctx.fillRect(0, Math.round(mid), W, 1)
      ctx.beginPath()
      if (w.length < 2) {
        ctx.moveTo(0, mid)
        ctx.lineTo(W, mid)
      } else {
        for (var i = 0; i < w.length; i++) {
          var x = i / (w.length - 1) * W
          var y = mid - Math.max(-1, Math.min(1, w[i])) * amp
          if (i === 0) ctx.moveTo(x, y)
          else ctx.lineTo(x, y)
        }
      }
      ctx.lineJoin = "round"
      ctx.lineCap = "round"
      ctx.strokeStyle = grad
      // A wider faint pass under a bright core reads as glow; a third, wider
      // pass looked only slightly softer and cost a quarter more CPU.
      var passes = [[3.2, 0.24], [1.4, 1]]
      for (var p = 0; p < passes.length; p++) {
        ctx.lineWidth = passes[p][0]
        ctx.globalAlpha = passes[p][1]
        ctx.stroke()
      }
      ctx.globalAlpha = 1
    }

    // LED dot matrix: a column of round dots per band lighting from the
    // bottom, unlit dots faintly visible, a peak dot per column that hangs
    // for a moment and then falls.
    function stepPeaks(l, dt) {
      var p = peaks.slice(), held = peakHeld.slice()
      for (var i = 0; i < l.length; i++) {
        var v = l[i] || 0
        if (p[i] === undefined || v >= p[i]) { p[i] = v; held[i] = 0.45 }
        else if (held[i] > 0) held[i] -= dt
        else p[i] = Math.max(v, p[i] - dt * 0.9)
      }
      peaks = p
      peakHeld = held
    }

    function paintMatrix(ctx) {
      var l = viz.levels || []
      var n = l.length || 32
      var cols = palette(n)
      var W = width, H = height
      var rowsLit = 7
      var cw = W / n, ch = H / (rowsLit + 0.4)
      var rad = Math.max(1.2, Math.min(cw, ch) * 0.34)
      var off = rgba(viz.colorAt(0, 1), 0.07)
      for (var i = 0; i < n; i++) {
        var lit = Math.round((l[i] || 0) * rowsLit)
        var peak = Math.min(rowsLit - 1, Math.round((peaks[i] || 0) * rowsLit) - 1)
        var cx = (i + 0.5) * cw
        for (var r = 0; r < rowsLit; r++) {
          var y = H - (r + 0.7) * ch
          var on = r < lit
          // Brighter towards the top of a lit column.
          ctx.fillStyle = on ? rgba(cols[i], 0.55 + 0.45 * (r + 1) / rowsLit)
            : r === peak && peak >= 0 ? rgba(cols[i], 0.95) : off
          ctx.beginPath()
          ctx.arc(cx, y, rad, 0, Math.PI * 2)
          ctx.fill()
        }
      }
    }

    // Starfield: stars stream out of the middle towards the viewer. Louder
    // music flies faster; a sudden rise in bass fires a burst. Each star is
    // launched by a band (picked by loudness) and wears its colour.
    function stepStars(l, dt, bass) {
      var n = l.length || 32
      var list = []
      var speed = 0.25 + energy * 2.6 + bass * 1.2
      for (var i = 0; i < stars.length; i++) {
        var s = stars[i]
        s.pz = s.z
        s.z -= dt * speed
        if (s.z > 0.04) list.push(s)
      }
      var births = dt * (18 + energy * 160)
      if (bass - lastBass > 0.12) births += 24 + bass * 30
      var total = 0
      for (var b = 0; b < n; b++) total += (l[b] || 0) + 0.02
      for (var k = 0; k < births && list.length < 320; k++) {
        var pick = Math.random() * total, band = 0
        for (; band < n - 1; band++) { pick -= (l[band] || 0) + 0.02; if (pick <= 0) break }
        var a = Math.random() * Math.PI * 2
        var d = 0.05 + Math.random() * 0.95
        list.push({ x: Math.cos(a) * d, y: Math.sin(a) * d, z: 1, pz: 1, band: band })
      }
      stars = list
    }

    function paintStars(ctx) {
      var l = viz.levels || []
      var n = l.length || 32
      var cols = palette(n)
      var W = width, H = height
      var cx = W / 2, cy = H / 2
      var sx = W * 0.5, sy = H * 0.5
      ctx.lineCap = "round"
      for (var i = 0; i < stars.length; i++) {
        var s = stars[i]
        var px = cx + s.x / s.z * sx * 0.35, py = cy + s.y / s.z * sy * 0.35
        if (px < -4 || px > W + 4 || py < -4 || py > H + 4) continue
        var qx = cx + s.x / s.pz * sx * 0.35, qy = cy + s.y / s.pz * sy * 0.35
        // A short tail behind the star, so fast flight reads as speed.
        var dx = px - qx, dy = py - qy, len = Math.sqrt(dx * dx + dy * dy)
        var maxTail = 3 + 9 * (1 - s.z)
        if (len > maxTail) { qx = px - dx / len * maxTail; qy = py - dy / len * maxTail }
        var near = 1 - s.z
        var c = cols[Math.min(n - 1, s.band)]
        ctx.strokeStyle = rgba(c, 0.15 + 0.45 * near)
        ctx.lineWidth = 0.5 + 1.4 * near
        ctx.beginPath()
        ctx.moveTo(qx, qy)
        ctx.lineTo(px, py)
        ctx.stroke()
        ctx.fillStyle = rgba(c, 0.4 + 0.6 * near)
        ctx.beginPath()
        ctx.arc(px, py, 0.6 + 1.6 * near, 0, Math.PI * 2)
        ctx.fill()
      }
    }

  }

  MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: viz.clicked()
  }
}
