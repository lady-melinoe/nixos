import QtQuick

Item {
    id: root

    required property var stars
    property real centerX: 0
    property real centerY: 0
    property real pxPerDegree: 20
    property real angle: 0
    property real glyphSize: 30
    property url glyph: "glyphs/placeholder.png"

    Repeater {
        model: root.stars

        Image {
            required property var modelData
            readonly property real c: Math.cos(root.angle)
            readonly property real s: Math.sin(root.angle)
            readonly property real px: root.centerX + root.pxPerDegree * (modelData[0] * c - modelData[1] * s)
            readonly property real py: root.centerY + root.pxPerDegree * (modelData[0] * s + modelData[1] * c)

            width: root.glyphSize
            height: root.glyphSize
            x: root.width / 2 + px - width / 2
            y: root.height / 2 - py - height / 2
            source: root.glyph
            smooth: false
        }
    }
}
