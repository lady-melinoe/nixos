import QtQuick
import QtQuick.Effects
import Quickshell

Item {
    id: root

    property real progress: 0
    property bool interactive: true
    property url wallpaper: "file:///nix/store/shny4fscgvlyji1f9ppn5h5ysvighkn9-splash.png"

    property color tint: "#240844"
    property real tintOpacity: 0.35
    property real glassStrength: 0.35
    property real broadScale: 220
    property real broadRefraction: 6
    property real fineScale: 14
    property real fineRefraction: 1.5
    property real sheen: 0.012
    property color text: "#E8E0FF"
    property color accent: "#AC70FF"

    readonly property real pad: 96
    readonly property real half: Math.floor(width / 2)
    readonly property real rightW: width - half
    readonly property real leftX: -half * (1 - progress)
    readonly property real rightX: half + rightW * (1 - progress)
    readonly property real seamOpacity: 0.25 * Math.min(1, (1 - progress) * 10)

    readonly property Item leftDoor: leftDoorArea
    readonly property Item rightDoor: rightDoorArea

    Item {
        id: leftDoorArea
        x: root.leftX
        width: root.interactive ? root.half : 0
        height: root.height
    }

    Item {
        id: rightDoorArea
        x: root.rightX
        width: root.interactive ? root.rightW : 0
        height: root.height
    }

    Item {
        id: frostSource
        x: -root.pad
        y: -root.pad
        width: root.width + 2 * root.pad
        height: root.height + 2 * root.pad
        visible: false
        layer.enabled: true

        Image {
            anchors.fill: parent
            source: root.wallpaper
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
        }

        Image {
            x: root.pad
            y: root.pad
            width: root.width
            height: root.height
            source: root.wallpaper
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
        }

        Rectangle {
            anchors.fill: parent
            color: root.tint
            opacity: root.tintOpacity
        }
    }

    MultiEffect {
        id: blurred
        x: frostSource.x
        y: frostSource.y
        width: frostSource.width
        height: frostSource.height
        source: frostSource
        autoPaddingEnabled: false
        blurEnabled: true
        blur: 1.0
        blurMax: 64
        saturation: 0.2
        visible: false
        layer.enabled: true
    }

    ShaderEffect {
        id: offsets
        width: root.width
        height: root.height
        fragmentShader: "shaders/offsets.frag.qsb"
        visible: false
        layer.enabled: true
        layer.format: ShaderEffectSource.RGBA16F

        property vector2d viewSize: Qt.vector2d(width, height)
        property real broadScale: root.broadScale
        property real broadRefraction: root.broadRefraction * root.glassStrength
        property real fineScale: root.fineScale
        property real fineRefraction: root.fineRefraction * root.glassStrength
    }

    ShaderEffect {
        width: root.width
        height: root.height
        fragmentShader: "shaders/frost.frag.qsb"
        visible: root.progress > 0
        layer.enabled: root.progress === 1

        property var blurred: blurred
        property var offsets: offsets
        property vector2d viewSize: Qt.vector2d(width, height)
        property vector2d lightDir: Qt.vector2d(-0.6, -0.8)
        property real pad: root.pad
        property real leftX: root.leftX
        property real leftW: root.half
        property real rightX: root.rightX
        property real rightW: root.rightW
        property real sheen: root.sheen * root.glassStrength
    }

    Rectangle {
        x: root.leftX + root.half - 1
        width: 1
        height: root.height
        color: "white"
        opacity: root.seamOpacity
    }

    Rectangle {
        x: root.rightX
        width: 1
        height: root.height
        color: "white"
        opacity: root.seamOpacity
    }

    Item {
        id: deco
        width: root.width
        height: root.height

        Repeater {
            model: 7

            Image {
                required property int index
                readonly property real angle: 2 * Math.PI * index / 7 - Math.PI / 2

                width: 75
                height: 75
                x: deco.width / 2 + 250 * Math.cos(angle) - width / 2
                y: deco.height / 2 - 250 * Math.sin(angle) - height / 2
                source: "glyphs/placeholder.png"
                smooth: false
            }
        }

        Repeater {
            model: 5

            Image {
                required property int index
                readonly property real angle: 2 * Math.PI * index / 5 + Math.PI / 2 + Math.PI / 5

                width: 45
                height: 45
                x: deco.width / 2 + 145 * Math.cos(angle) - width / 2
                y: deco.height / 2 - 145 * Math.sin(angle) - height / 2
                source: "glyphs/placeholder.png"
                smooth: false
            }
        }

        Constellation {
            id: andromeda
            anchors.fill: parent
            centerX: 405.7
            centerY: -207.8
            pxPerDegree: 30.71
            stars: [
                [4.74, -10.33],
                [-0.89, -5.73],
                [-1.28, -8.53],
                [-1.28, -10.13],
                [-7.31, -3.83],
                [-4.78, -0.93],
                [-3.42, 1.67],
                [-17.80, 2.87],
                [-12.75, 9.17],
                [-7.11, 7.77],
                [2.99, -0.73],
                [17.56, 2.87],
                [10.57, 7.07],
                [10.18, 4.87],
                [10.57, 3.87]
            ]
        }

        Constellation {
            id: pisces
            anchors.fill: parent
            centerX: -479.1
            centerY: -302.6
            pxPerDegree: 26.46
            glyphSize: 22.5
            stars: [
                [22.74, -7.16],
                [20.30, -9.16],
                [16.63, -8.66],
                [17.12, -4.86],
                [20.05, -4.06],
                [12.47, -3.56],
                [0.24, -2.86],
                [-3.18, -2.56],
                [-5.87, -2.86],
                [-9.78, -4.36],
                [-12.47, -4.96],
                [-15.41, -7.26],
                [-17.61, -7.66],
                [-13.45, -1.26],
                [-11.49, 1.64],
                [-10.03, 4.84],
                [-8.80, 8.74],
                [-5.14, 10.54],
                [-5.87, 14.14],
                [-7.09, 16.84],
                [-5.38, 19.64]
            ]
        }

        Constellation {
            id: scorpius
            anchors.fill: parent
            centerX: -621.6
            centerY: 239.3
            pxPerDegree: 24.45
            glyphSize: 22.5
            stars: [
                [8.69, 12.36],
                [7.19, 12.66],
                [9.76, 9.56],
                [9.98, 6.06],
                [10.41, 2.96],
                [5.26, 6.56],
                [3.55, 5.76],
                [2.05, 3.96],
                [-0.95, -2.14],
                [-1.38, -5.84],
                [-2.02, -10.24],
                [-5.67, -11.04],
                [-11.02, -10.84],
                [-13.38, -7.94],
                [-12.09, -6.84],
                [-10.38, -4.94]
            ]
        }
    }

    Item {
        x: root.leftX
        width: root.half
        height: root.height
        clip: true

        ShaderEffectSource {
            width: root.width
            height: root.height
            sourceItem: deco
            hideSource: true
        }
    }

    Item {
        x: root.rightX
        width: root.rightW
        height: root.height
        clip: true

        ShaderEffectSource {
            x: -root.half
            width: root.width
            height: root.height
            sourceItem: deco
            hideSource: true
        }
    }
}
