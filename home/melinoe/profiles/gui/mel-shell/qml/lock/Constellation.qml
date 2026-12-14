import QtQuick
import QtQuick.Effects
import QtQuick.Shapes

Item {
    id: root

    required property var stars
    property var edges: []
    property real centerX: 0
    property real centerY: 0
    property real pxPerDegree: 20
    property real angle: 0
    property real glyphSize: 30
    property url glyph: "glyphs/placeholder.png"
    property var glyphs: []
    property bool showLines: true
    property bool showGlyphs: true
    property bool etched: true
    property Item etchTarget: null
    property Item glyphTarget: null
    property real maskWidth: 3
    property color lineColor: "white"
    property real lineWidth: 2
    property real etchWidth: 1.5
    property real etchDepth: 0.8
    property real etchOpacity: 1

    function point(i) {
        const c = Math.cos(angle), s = Math.sin(angle);
        const p = stars[i];
        const px = centerX + pxPerDegree * (p[0] * c - p[1] * s);
        const py = centerY + pxPerDegree * (p[0] * s + p[1] * c);
        return Qt.point(width / 2 + px, height / 2 - py);
    }

    function lines(dx, dy) {
        return edges.map(e => {
            const a = point(e[0]), b = point(e[1]);
            return [Qt.point(a.x + dx, a.y + dy), Qt.point(b.x + dx, b.y + dy)];
        });
    }

    Shape {
        anchors.fill: parent
        visible: root.showLines && !root.etched
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: root.lineColor
            strokeWidth: root.lineWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap

            PathMultiline {
                paths: root.lines(0, 0)
            }
        }
    }

    Shape {
        anchors.fill: parent
        visible: root.showLines && root.etched && !root.etchTarget
        opacity: root.etchOpacity
        preferredRendererType: Shape.CurveRenderer
        layer.enabled: visible
        layer.effect: MultiEffect {
            blurEnabled: true
            blur: 0.15
            blurMax: 4
        }

        ShapePath {
            strokeColor: Qt.rgba(0, 0, 0, 0.16)
            strokeWidth: root.etchWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap

            PathMultiline {
                paths: root.lines(-root.etchDepth, -root.etchDepth)
            }
        }

        ShapePath {
            strokeColor: Qt.rgba(1, 1, 1, 0.22)
            strokeWidth: root.etchWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap

            PathMultiline {
                paths: root.lines(root.etchDepth, root.etchDepth)
            }
        }

        ShapePath {
            strokeColor: Qt.rgba(1, 1, 1, 0.10)
            strokeWidth: root.etchWidth + 1
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap

            PathMultiline {
                paths: root.lines(0, 0)
            }
        }
    }

    Shape {
        parent: root.etchTarget ? root.etchTarget : root
        width: root.width
        height: root.height
        visible: root.showLines && root.etched && root.etchTarget !== null
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: "white"
            strokeWidth: root.maskWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap

            PathMultiline {
                paths: root.lines(0, 0)
            }
        }
    }

    Repeater {
        model: root.stars

        Item {
            id: slot

            required property int index
            readonly property point p: root.point(index)
            readonly property bool custom: (root.glyphs[index] ?? "") !== ""

            Image {
                parent: root.glyphTarget ? root.glyphTarget : root
                width: root.glyphSize
                height: root.glyphSize
                x: slot.p.x - width / 2
                y: slot.p.y - height / 2
                visible: root.showGlyphs
                source: slot.custom ? root.glyphs[slot.index] : root.glyph
                sourceSize: slot.custom ? Qt.size(root.glyphSize * 2, root.glyphSize * 2) : undefined
                smooth: slot.custom
                mipmap: slot.custom
            }
        }
    }
}
