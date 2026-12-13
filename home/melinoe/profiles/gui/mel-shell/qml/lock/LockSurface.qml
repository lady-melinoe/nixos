import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io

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

    SystemClock {
        id: clock
        precision: SystemClock.Minutes
    }

    FileView {
        id: hostname
        path: "/etc/hostname"
        blockLoading: true
    }

    Item {
        id: deco
        width: root.width
        height: root.height

        Text {
            id: time
            anchors.centerIn: parent
            text: Qt.formatDateTime(clock.date, "HH:mm")
            color: root.text
            font.pixelSize: Math.round(root.height * 0.18)
            font.weight: Font.Light
        }

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: time.top
            text: hostname.text().trim()
            color: root.accent
            font.pixelSize: Math.round(root.height * 0.025)
            font.letterSpacing: 4
        }

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: time.bottom
            text: Qt.formatDateTime(clock.date, "dddd d MMMM")
            color: root.text
            opacity: 0.8
            font.pixelSize: Math.round(root.height * 0.025)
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
