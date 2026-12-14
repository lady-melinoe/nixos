import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import "glyphs.js" as G

ShellRoot {
    PanelWindow {
        id: win
        screen: Quickshell.screens.find(s => s.name === "eDP-1") ?? Quickshell.screens[0]
        anchors { top: true; left: true }
        implicitWidth: 300
        implicitHeight: 300
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Background
        WlrLayershell.namespace: "melinoe-glyph-src"
        mask: Region {}

        property string outRoot: Quickshell.env("GLYPH_OUT") || Quickshell.shellDir + "/../qml/lock/glyphs/"
        property var only: (Quickshell.env("GLYPH_SCRIPTS") || "").split(",").filter(s => s.length > 0)
        property real stroke: (G.style[jobs[job][0]] || {}).stroke || 22
        property real dot: (G.style[jobs[job][0]] || {}).dot || 22
        property real margin: 34

        property var jobs: {
            const out = [];
            for (const script in G.scripts) {
                if (only.length > 0 && only.indexOf(script) < 0)
                    continue;
                for (const name in G.scripts[script])
                    out.push([script, name, G.scripts[script][name]]);
            }
            return out;
        }
        property int job: 0
        property var glyph: jobs.length > 0 ? jobs[job][2] : ({ strokes: [] })

        function onSegment(p, a, b, eps) {
            const dx = b[0] - a[0], dy = b[1] - a[1];
            const len2 = dx * dx + dy * dy;
            let t = len2 > 0 ? ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / len2 : 0;
            t = Math.max(0, Math.min(1, t));
            const ex = a[0] + t * dx - p[0], ey = a[1] + t * dy - p[1];
            return ex * ex + ey * ey <= eps * eps;
        }

        property var layout: {
            const strokes = glyph.strokes;
            let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
            for (const s of strokes.concat([glyph.dots || []]))
                for (const p of s) {
                    x0 = Math.min(x0, p[0]); y0 = Math.min(y0, p[1]);
                    x1 = Math.max(x1, p[0]); y1 = Math.max(y1, p[1]);
                }
            const w = x1 - x0, h = y1 - y0;
            const box = 256 - 2 * margin;
            const k = box / Math.max(w, h, 1e-9);
            const ox = 128 - (x0 + w / 2) * k, oy = 128 - (y0 + h / 2) * k;
            const tf = p => Qt.point(ox + p[0] * k, oy + p[1] * k);
            const eps = 0.02 * Math.max(w, h);
            let dots = glyph.dots;
            if (!dots) {
                dots = [];
                strokes.forEach((s, i) => {
                    const a = s[0], b = s[s.length - 1];
                    if (Math.hypot(a[0] - b[0], a[1] - b[1]) < eps)
                        return;
                    const cum = [0];
                    for (let q = 0; q + 1 < s.length; q++)
                        cum.push(cum[q] + Math.hypot(s[q + 1][0] - s[q][0], s[q + 1][1] - s[q][1]));
                    const total = cum[cum.length - 1];
                    [[a, true], [b, false]].forEach(([p, atStart]) => {
                        let joined = false;
                        strokes.forEach((o, j) => {
                            for (let q = 0; q + 1 < o.length; q++) {
                                if (j === i && (atStart ? cum[q] < 4 * eps : total - cum[q + 1] < 4 * eps))
                                    continue;
                                if (onSegment(p, o[q], o[q + 1], eps))
                                    joined = true;
                            }
                        });
                        if (!joined)
                            dots.push(p);
                    });
                });
            }
            return { paths: strokes.map(s => s.map(tf)), dots: dots.map(tf), dotScale: glyph.dotScale || 1 };
        }

        Item {
            id: box
            width: 256
            height: 256

            Shape {
                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                ShapePath {
                    strokeColor: "white"
                    strokeWidth: win.stroke
                    fillColor: "transparent"
                    capStyle: ShapePath.RoundCap
                    joinStyle: ShapePath.RoundJoin
                    PathMultiline {
                        paths: win.layout.paths
                    }
                }
            }

            Repeater {
                model: win.layout.dots
                Rectangle {
                    required property var modelData
                    width: win.dot * 2 * win.layout.dotScale
                    height: width
                    radius: width / 2
                    color: "white"
                    x: modelData.x - width / 2
                    y: modelData.y - height / 2
                }
            }
        }

        Timer {
            id: tick
            interval: 300
            running: win.jobs.length > 0
            onTriggered: box.grabToImage(r => {
                const j = win.jobs[win.job];
                console.warn("saved", j[0] + "/" + j[1], r.saveToFile(win.outRoot + j[0] + "/" + j[1] + ".png"));
                if (win.job + 1 >= win.jobs.length) {
                    Qt.quit();
                    return;
                }
                win.job += 1;
                tick.restart();
            }, Qt.size(256, 256))
        }
    }
}
