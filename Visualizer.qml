import QtQuick
import qs.Commons

// The popup's visualizer: bars, or one of two 3D scenes drawn on a Canvas
// from the same spectrum, coloured with the artwork palette.
//   dots   a ring of dots seen from just above, turning (faster with bass)
//   vector the spectrum over time as a swaying 3D wireframe landscape
Item {
  id: viz

  property var levels: []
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
      requestPaint()
    }

    onAnimatingChanged: {
      lastTick = 0
      if (!animating) requestPaint()
    }
    onStyleChanged: requestPaint()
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

    // The spectrum over time as a wireframe landscape: newest row in
    // front, older rows receding, each row hiding what's behind it,
    // the whole surface swaying round in 3D.
    function paintVector(ctx) {
      var h = history
      if (!h.length) return
      var n = h[0].length || 32
      var cols = palette(n)
      var W = width, H = height
      var yaw = Math.sin(sway) * 0.4
      var cy = Math.cos(yaw), sy = Math.sin(yaw)
      var span = W * 0.46, depthStep = W * 0.04, lift = H * 0.6
      var camera = W * 1.1, horizon = H * 0.02, ground = H * 1.12
      // Turned to either side, the nearest point still sits on the ground
      // line: depth is measured from the closest the surface can come.
      var nearest = -span * Math.sin(0.4)
      var bg = viz.background
      var grad = ctx.createLinearGradient(0, 0, W, 0)
      grad.addColorStop(0, rgba(cols[0], 1))
      grad.addColorStop(1, rgba(cols[n - 1], 1))
      for (var r = h.length - 1; r >= 0; r--) {
        var row = h[r]
        var zRow = r * depthStep - (rows * depthStep) / 2
        var pts = []
        for (var i = 0; i < n; i++) {
          var x = (i / (n - 1) * 2 - 1) * span
          var z = zRow
          // Yaw around the vertical axis through the middle.
          var xr = x * cy - z * sy
          var zr = x * sy + z * cy + (rows * depthStep) / 2 - nearest
          var f = camera / (camera + zr * 1.6)
          var px = W / 2 + xr * f
          var base = horizon + (ground - horizon) * f
          pts.push([px, base - (row[i] || 0) * lift * f, base])
        }
        // Fill under the line in the popup colour to hide rows behind.
        ctx.beginPath()
        ctx.moveTo(pts[0][0], pts[0][2])
        for (var a = 0; a < pts.length; a++) ctx.lineTo(pts[a][0], pts[a][1])
        ctx.lineTo(pts[pts.length - 1][0], pts[pts.length - 1][2])
        ctx.closePath()
        ctx.fillStyle = rgba(bg, 1)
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
  }

  MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: viz.clicked()
  }
}
