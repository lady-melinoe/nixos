import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import Quickshell.Services.UPower
import "../" as Bar
import "../modules" as Modules

Item {
    id: root

    property real progress: 0
    property bool interactive: true
    property url wallpaper: "file:///nix/store/shny4fscgvlyji1f9ppn5h5ysvighkn9-splash.png"

    property color tint: "#240844"
    property real tintOpacity: 0.35
    property real glassStrength: 0.75
    property real broadScale: 220
    property real broadRefraction: 6
    property real fineScale: 14
    property real fineRefraction: 1.5
    property real sheen: 0.012
    property bool showGlyphs: true
    property real etchRefraction: 4
    property real etchBrightness: 0.05
    property real etchSheen: 0.12
    property real etchWobble: 1.6
    property real etchWobbleScale: 60
    property real etchDepthVariation: 0.7
    property real etchDepthScale: 45
    property real etchGrit: 0.35
    property real etchGlint: 0.35
    property bool showEtch: true
    property real etchRest: 0.25
    property real glyphRelief: -1
    property real reveal: 0
    property real starGlow: 0
    property int keyCount: 0
    property bool lockedOut: false
    signal elementTapped
    signal centreTapped
    property real fingerprint: 0
    property color fingerprintColor: "#FFC233"
    property real fingerprintStrength: 0.85
    property bool showKeyboard: false
    property bool keyboardInteractive: true
    readonly property real keyboardOffset: showKeyboard ? Bar.Osk.keyboardHeight * Bar.Osk.shown : 0
    property bool capsLock: false
    property color capsColor: "#FFD24A"
    property real capsStrength: 0.45
    property real caps: capsLock ? 1 : 0

    Behavior on caps {
        NumberAnimation {
            duration: 350
            easing.type: Easing.InOutQuad
        }
    }
    property color keyColor: "#D9C4FF"
    property color lockoutColor: "#FF4A6A"
    property real lockoutStrength: 0.35
    property real lockout: lockedOut ? 1 : 0

    Behavior on lockout {
        NumberAnimation {
            duration: 400
        }
    }
    property real clearGlow: 0
    property color clearGlowColor: "#4F8CFF"
    property real keyPulse: 1.2
    readonly property real etchStrength: !showEtch ? 0 : etchRest + (1 - etchRest) * Math.min(1, 2.5 * Math.sin(Math.PI * progress))
    property real ringEtchWidth: 5
    property real glow: 0
    property color glowColor: "#D9C4FF"
    property color text: "#E8E0FF"
    property color accent: "#AC70FF"
    property color statusColor: "#E8E0FF"

    readonly property real pad: 96
    readonly property real half: Math.floor(width / 2)
    readonly property real rightW: width - half
    readonly property real leftX: -half * (1 - progress)
    readonly property real rightX: half + rightW * (1 - progress)
    readonly property real seamOpacity: 0.25 * Math.min(1, (1 - progress) * 10)

    readonly property Item leftDoor: leftDoorArea
    readonly property Item rightDoor: rightDoorArea
    readonly property Item keyboardArea: oskView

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

    Item {
        id: etchLines
        width: root.width
        height: root.height
        visible: false
    }

    Item {
        id: ringEtchLines
        width: root.width
        height: root.height
        visible: false
    }

    Item {
        id: etchGlyphs
        width: root.width
        height: root.height
        visible: false
    }

    Item {
        id: starGlyphs
        width: root.width
        height: root.height
        visible: false
    }

    MultiEffect {
        id: starGlyphMask
        width: root.width
        height: root.height
        source: starGlyphs
        blurEnabled: true
        blur: 0.2
        blurMax: 4
        visible: false
        layer.enabled: true
    }

    Item {
        id: pulseGlyphs
        width: root.width
        height: root.height
        visible: false
    }

    MultiEffect {
        id: pulseMask
        width: root.width
        height: root.height
        source: pulseGlyphs
        blurEnabled: true
        blur: 0.4
        blurMax: 12
        visible: false
        layer.enabled: true
    }

    Item {
        id: capsGlyphs
        width: root.width
        height: root.height
        visible: false
    }

    MultiEffect {
        id: capsMask
        width: root.width
        height: root.height
        source: capsGlyphs
        blurEnabled: true
        blur: 0.6
        blurMax: 16
        visible: false
        layer.enabled: true
    }

    Item {
        id: thebanGlyphs
        width: root.width
        height: root.height
        visible: false
    }

    MultiEffect {
        id: thebanMask
        width: root.width
        height: root.height
        source: thebanGlyphs
        blurEnabled: true
        blur: 0.5
        blurMax: 12
        visible: false
        layer.enabled: true
    }

    MultiEffect {
        id: glyphMask
        width: root.width
        height: root.height
        source: etchGlyphs
        blurEnabled: true
        blur: 0.2
        blurMax: 4
        visible: false
        layer.enabled: true
    }

    MultiEffect {
        id: ringMask
        width: root.width
        height: root.height
        source: ringEtchLines
        blurEnabled: true
        blur: 0.35
        blurMax: 6
        visible: false
        layer.enabled: true
    }

    MultiEffect {
        id: ringHalo
        width: root.width
        height: root.height
        source: ringEtchLines
        autoPaddingEnabled: false
        blurEnabled: true
        blur: 1.0
        blurMax: 32
        brightness: 0.0
        visible: false
        layer.enabled: true
    }

    MultiEffect {
        id: etchMask
        width: root.width
        height: root.height
        source: etchLines
        blurEnabled: true
        blur: 0.35
        blurMax: 6
        visible: false
        layer.enabled: true
    }

    ShaderEffect {
        id: etchRough
        width: root.width
        height: root.height
        fragmentShader: "shaders/etch.frag.qsb"
        visible: false
        layer.enabled: true

        property var source: etchMask
        property var ringSource: ringMask
        property var haloSource: ringHalo
        property var glyphSource: glyphMask
        property vector2d viewSize: Qt.vector2d(width, height)
        property real wobble: root.etchWobble
        property real wobbleScale: root.etchWobbleScale
        property real depthVariation: root.etchDepthVariation
        property real depthScale: root.etchDepthScale
        property real grit: root.etchGrit
        property real lineAmount: 1
    }

    ShaderEffect {
        id: gradLines
        width: root.width
        height: root.height
        fragmentShader: "shaders/grad.frag.qsb"
        visible: false
        layer.enabled: true
        layer.format: ShaderEffectSource.RGBA16F

        property var etch: etchRough
        property var stars: starGlyphMask
        property vector2d viewSize: Qt.vector2d(width, height)
        property real glyphPass: 0
    }

    ShaderEffect {
        id: gradGlyphs
        width: root.width
        height: root.height
        fragmentShader: "shaders/grad.frag.qsb"
        visible: false
        layer.enabled: true
        layer.format: ShaderEffectSource.RGBA16F

        property var etch: etchRough
        property var stars: starGlyphMask
        property vector2d viewSize: Qt.vector2d(width, height)
        property real glyphPass: 1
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

        property var blurred: blurred
        property var offsets: offsets
        property var etch: etchRough
        property vector2d viewSize: Qt.vector2d(width, height)
        property vector2d lightDir: Qt.vector2d(-0.6, -0.8)
        property real pad: root.pad
        property real leftX: root.leftX
        property real leftW: root.half
        property real rightX: root.rightX
        property real rightW: root.rightW
        property real sheen: root.sheen * root.glassStrength
        property real etchRefraction: root.etchRefraction
        property real etchBrightness: root.etchBrightness
        property real etchSheen: root.etchSheen
        property real glint: root.showEtch ? root.etchGlint * Math.sin(Math.PI * root.progress) : 0
        property real travel: root.half * (1 - root.progress)
        property real etchStrength: root.etchStrength
        property real glyphRelief: root.glyphRelief
        property real starGlow: root.starGlow
        property real reveal: root.reveal
        property var stars: starGlyphMask
        property var pulse: pulseMask
        property real keyPulse: root.keyPulse
        property color keyColor: root.keyColor
        property var capsSource: capsMask
        property real caps: root.caps * root.capsStrength
        property color capsColor: root.capsColor
        property real lockout: root.lockout * root.lockoutStrength
        property color lockoutColor: root.lockoutColor
        property real clearGlow: root.clearGlow
        property color clearGlowColor: root.clearGlowColor
        property var fingerprintSource: thebanMask
        property var gradLines: gradLines
        property var gradGlyphs: gradGlyphs
        property real fingerprint: root.fingerprint * root.fingerprintStrength
        property color fingerprintColor: root.fingerprintColor
        property real glow: root.glow
        property color glowColor: root.glowColor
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

    Repeater {
        model: 5

        Item {
            required property int index
            readonly property real angle: 2 * Math.PI * index / 5 + 3 * Math.PI / 2 + Math.PI / 5

            width: 64
            height: 64
            x: root.width / 2 + 145 * Math.cos(angle) - width / 2
            y: root.height / 2 - 145 * Math.sin(angle) - height / 2
            enabled: root.progress === 1

            TapHandler {
                onTapped: root.elementTapped()
            }
        }
    }

    Item {
        width: 100
        height: 100
        x: root.width / 2 - 50
        y: root.height / 2 - 50
        enabled: root.progress === 1

        TapHandler {
            onTapped: eventPoint => {
                const dx = eventPoint.position.x - 50;
                const dy = 50 - eventPoint.position.y;
                const apothem = 114 * Math.cos(2 * Math.PI / 5);
                for (let k = 0; k < 5; k++) {
                    const a = 2 * Math.PI * k / 5 + 3 * Math.PI / 2 + Math.PI / 5;
                    if (dx * Math.cos(a) + dy * Math.sin(a) > apothem)
                        return;
                }
                root.centreTapped();
            }
        }
    }

    SystemClock {
        id: clock
        precision: SystemClock.Minutes
    }

    Row {
        id: status

        readonly property var battery: UPower.displayDevice
        readonly property bool hasBattery: battery && battery.isLaptopBattery
        readonly property real pct: hasBattery ? battery.percentage * 100 : 0
        readonly property bool charging: hasBattery && (battery.state === UPowerDeviceState.Charging || battery.state === UPowerDeviceState.PendingCharge)
        readonly property string icon: charging ? "\uf0e7" : pct > 90 ? "\uf240" : pct > 60 ? "\uf241" : pct > 30 ? "\uf242" : pct > 10 ? "\uf243" : "\uf244"

        x: root.rightX + root.rightW - width - 3
        y: root.height - 36 - root.keyboardOffset
        height: 36
        spacing: 4
        visible: root.progress > 0

        Item {
            visible: status.hasBattery
            width: batteryText.implicitWidth + 14
            height: 36

            Text {
                id: batteryText
                anchors.centerIn: parent
                text: Math.round(status.pct) + "% " + status.icon
                color: root.statusColor
                font.pixelSize: 13
                font.family: "Symbols Nerd Font"
            }
        }

        Item {
            width: clockText.implicitWidth + 14
            height: 36

            Text {
                id: clockText
                anchors.centerIn: parent
                text: Qt.formatTime(clock.date, "hh:mm AP")
                color: root.statusColor
                font.pixelSize: 13
                font.family: "Symbols Nerd Font"
            }
        }

        Item {
            width: powerText.implicitWidth + 6
            height: 36

            Text {
                id: powerText
                anchors.centerIn: parent
                text: "\uf011"
                visible: false
                font.pixelSize: 13
                font.family: "Symbols Nerd Font"
            }
        }
    }

    Item {
        id: deco
        width: root.width
        height: root.height

        Shape {
            id: ringLines

            parent: ringEtchLines
            anchors.fill: parent
            visible: true
            preferredRendererType: Shape.CurveRenderer

            function ringPoint(n, r, offset, i) {
                const a = 2 * Math.PI * i / n + offset;
                return Qt.point(width / 2 + r * Math.cos(a), height / 2 - r * Math.sin(a));
            }

            ShapePath {
                strokeColor: "white"
                strokeWidth: root.ringEtchWidth
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap

                PathMultiline {
                    paths: {
                        const s = ringLines;
                        const lines = [];
                        for (let i = 0; i < 7; i++)
                            lines.push([s.ringPoint(7, 246, -Math.PI / 2, i), s.ringPoint(7, 246, -Math.PI / 2, (i + 1) % 7)]);
                        for (let i = 0; i < 5; i++)
                            for (let j = i + 1; j < 5; j++)
                                lines.push([s.ringPoint(5, 114, 3 * Math.PI / 2 + Math.PI / 5, i), s.ringPoint(5, 114, 3 * Math.PI / 2 + Math.PI / 5, j)]);
                        return lines;
                    }
                }
            }
        }

        Repeater {
            model: 7

            Item {
                id: slot

                required property int index
                readonly property real angle: 2 * Math.PI * index / 7 - Math.PI / 2

                Image {
                    width: 75
                    height: 75
                    x: deco.width / 2 + 282 * Math.cos(slot.angle) - width / 2
                    y: deco.height / 2 - 282 * Math.sin(slot.angle) - height / 2
                    parent: etchGlyphs
                    source: "glyphs/theban/" + ["n", "i", "l", "e", "m", "e", "o"][slot.index] + ".png"
                    sourceSize: Qt.size(150, 150)
                    visible: root.showGlyphs
                    smooth: true
                    mipmap: true
                }

                Image {
                    width: 75
                    height: 75
                    x: deco.width / 2 + 282 * Math.cos(slot.angle) - width / 2
                    y: deco.height / 2 - 282 * Math.sin(slot.angle) - height / 2
                    parent: thebanGlyphs
                    source: "glyphs/theban/" + ["n", "i", "l", "e", "m", "e", "o"][slot.index] + ".png"
                    sourceSize: Qt.size(150, 150)
                    visible: root.showGlyphs
                    smooth: true
                    mipmap: true
                }
            }
        }

        Repeater {
            model: 5

            Item {
                id: slot

                required property int index
                readonly property real angle: 2 * Math.PI * index / 5 + 3 * Math.PI / 2 + Math.PI / 5
                property real blink: 0

                Connections {
                    target: root

                    function onKeyCountChanged() {
                        if (root.opacity === 1 && root.keyCount > 0 && ((2 - (root.keyCount - 1)) % 5 + 5) % 5 === slot.index)
                            blinkAnim.restart();
                    }
                }

                SequentialAnimation {
                    id: blinkAnim

                    NumberAnimation {
                        target: slot
                        property: "blink"
                        to: 1
                        duration: 60
                        easing.type: Easing.OutCubic
                    }
                    NumberAnimation {
                        target: slot
                        property: "blink"
                        to: 0
                        duration: 450
                        easing.type: Easing.OutQuad
                    }
                }

                Image {
                    parent: capsGlyphs
                    width: 45
                    height: 45
                    x: deco.width / 2 + 145 * Math.cos(slot.angle) - width / 2
                    y: deco.height / 2 - 145 * Math.sin(slot.angle) - height / 2
                    source: "glyphs/elements/" + ["fire", "water", "spirit", "air", "earth"][slot.index] + ".png"
                    sourceSize: Qt.size(90, 90)
                    opacity: 1 - slot.blink
                    visible: root.showGlyphs
                    smooth: true
                    mipmap: true
                }

                Image {
                    parent: pulseGlyphs
                    width: 45
                    height: 45
                    x: deco.width / 2 + 145 * Math.cos(slot.angle) - width / 2
                    y: deco.height / 2 - 145 * Math.sin(slot.angle) - height / 2
                    source: "glyphs/elements/" + ["fire", "water", "spirit", "air", "earth"][slot.index] + ".png"
                    sourceSize: Qt.size(90, 90)
                    opacity: slot.blink
                    visible: root.showGlyphs
                    smooth: true
                    mipmap: true
                }

                Image {
                    width: 45
                    height: 45
                    x: deco.width / 2 + 145 * Math.cos(slot.angle) - width / 2
                    y: deco.height / 2 - 145 * Math.sin(slot.angle) - height / 2
                    parent: etchGlyphs
                    source: "glyphs/elements/" + ["fire", "water", "spirit", "air", "earth"][slot.index] + ".png"
                    sourceSize: Qt.size(90, 90)
                    visible: root.showGlyphs
                    smooth: true
                    mipmap: true
                }
            }
        }

        Constellation {
            id: andromeda
            anchors.fill: parent
            etchTarget: etchLines
            glyphTarget: starGlyphs
            centerX: 615.2
            centerY: -29.3
            pxPerDegree: 30.71
            angle: 13 * Math.PI / 8
            edges: [[0, 2], [2, 4], [4, 7], [2, 3], [4, 5], [5, 6], [6, 9], [9, 8], [0, 1], [1, 10], [10, 14], [14, 13], [13, 12], [14, 11]]
            glyphs: ["glyphs/etruscan/p.png", "glyphs/etruscan/a.png", "glyphs/etruscan/e.png", "glyphs/etruscan/t.png", "glyphs/etruscan/n.png", "glyphs/etruscan/i.png", "glyphs/etruscan/a.png", "glyphs/etruscan/s.png", "glyphs/etruscan/c.png", "glyphs/etruscan/h.png", "glyphs/etruscan/c.png", "glyphs/etruscan/e.png", "glyphs/etruscan/m.png", "glyphs/etruscan/i.png", "glyphs/etruscan/s.png"]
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
            etchTarget: etchLines
            glyphTarget: starGlyphs
            centerX: -353.6
            centerY: -302.6
            pxPerDegree: 26.46
            glyphSize: 20
            edges: [[0, 1], [1, 2], [2, 3], [3, 4], [4, 0], [3, 5], [5, 6], [6, 7], [7, 8], [8, 9], [9, 10], [10, 11], [11, 12], [12, 13], [13, 14], [14, 15], [15, 16], [16, 17], [17, 18], [18, 19], [19, 20], [20, 17]]
            glyphs: ["glyphs/brahmi/ra.png", "glyphs/brahmi/o.png", "glyphs/brahmi/ma.png", "glyphs/brahmi/va.png", "glyphs/brahmi/pha.png", "glyphs/brahmi/ha.png", "glyphs/brahmi/a.png", "glyphs/brahmi/ta.png", "glyphs/brahmi/i.png", "glyphs/brahmi/va.png", "glyphs/brahmi/a.png", "glyphs/brahmi/sa.png", "glyphs/brahmi/ta.png", "glyphs/brahmi/o.png", "glyphs/brahmi/va.png", "glyphs/brahmi/ha.png", "glyphs/brahmi/a.png", "glyphs/brahmi/ta.png", "glyphs/brahmi/i.png", "glyphs/brahmi/a.png", "glyphs/brahmi/ma.png"]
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
            etchTarget: etchLines
            glyphTarget: starGlyphs
            centerX: -601.6
            centerY: 242.3
            pxPerDegree: 24.45
            edges: [[1, 0], [0, 2], [2, 3], [3, 4], [2, 5], [5, 6], [6, 7], [7, 8], [8, 9], [9, 10], [10, 11], [11, 12], [12, 13], [13, 14], [14, 15]]
            glyphs: ["glyphs/ogham/edad.png", "glyphs/ogham/beith.png", "glyphs/ogham/luis.png", "glyphs/ogham/tinne.png", "glyphs/ogham/ailm.png", "glyphs/ogham/nion.png", "glyphs/ogham/edad.png", "glyphs/ogham/beith.png", "glyphs/ogham/luis.png", "glyphs/ogham/edad.png", "glyphs/ogham/sail.png", "glyphs/ogham/sail.png", "glyphs/ogham/idad.png", "glyphs/ogham/nion.png", "glyphs/ogham/gort.png", "glyphs/ogham/sail.png"]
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

        Constellation {
            id: corvus
            anchors.fill: parent
            etchTarget: etchLines
            glyphTarget: starGlyphs
            centerX: -783.0
            centerY: 393.0
            pxPerDegree: 28
            glyphSize: 26
            edges: [[0, 2], [2, 1], [1, 3], [3, 0], [3, 4]]
            glyphs: ["glyphs/linearb/wi.png", "glyphs/linearb/ro.png", "glyphs/linearb/po.png", "glyphs/linearb/ra.png", "glyphs/linearb/ka.png"]
            stars: [
                [0.84, 3.44],
                [-3.36, -2.46],
                [-2.43, 4.44],
                [2.24, -1.66],
                [2.71, -3.76]
            ]
        }

        Constellation {
            id: vulpecula
            anchors.fill: parent
            etchTarget: etchLines
            glyphTarget: starGlyphs
            centerX: -349.7
            centerY: -486.7
            pxPerDegree: 28
            angle: 9 * Math.PI / 8 - 5.37 * Math.PI / 180
            glyphSize: 26
            edges: [[0, 1], [1, 2], [2, 3], [3, 4], [4, 5]]
            glyphs: ["glyphs/inuktitut/ti.png", "glyphs/inuktitut/ri.png", "glyphs/inuktitut/ga.png", "glyphs/inuktitut/ni.png", "glyphs/inuktitut/a.png", "glyphs/inuktitut/q.png"]
            stars: [
                [9.42, -4.07],
                [6.59, -0.80],
                [0.97, -1.39],
                [-0.76, 2.29],
                [-3.90, 2.34],
                [-12.31, 1.64]
            ]
        }

        Constellation {
            id: taurus
            anchors.fill: parent
            etchTarget: etchLines
            glyphTarget: starGlyphs
            centerX: 566.4
            centerY: -409.8
            pxPerDegree: 17.76
            angle: 5 * Math.PI / 24 - 3 * Math.PI / 180
            glyphSize: 26
            edges: [[2, 0], [0, 3], [3, 4], [4, 5], [5, 6], [6, 10], [10, 1], [4, 7], [7, 11], [7, 8]]
            glyphs: ["glyphs/runic/isa.png", "glyphs/runic/jera.png", "glyphs/runic/raido.png", "glyphs/runic/gebo.png", "glyphs/runic/othala.png", "glyphs/runic/wunjo.png", "glyphs/runic/ehwaz.png", "glyphs/runic/laguz.png", "glyphs/runic/isa.png", "glyphs/runic/gebo.png", "glyphs/runic/mannaz.png", "glyphs/runic/laguz.png"]
            stars: [
                [-3.34, -0.32],
                [-15.39, 11.78],
                [-18.09, 4.31],
                [-1.59, -0.96],
                [0.51, -1.20],
                [-0.23, 0.71],
                [-1.59, 2.35],
                [5.08, -4.34],
                [13.66, -7.80],
                [8.24, 7.28],
                [-4.84, 6.13],
                [4.48, -10.84]
            ]
        }

        Constellation {
            id: virgo
            anchors.fill: parent
            etchTarget: etchLines
            glyphTarget: starGlyphs
            centerX: 55
            centerY: 410
            pxPerDegree: 16
            angle: -Math.PI / 12
            glyphSize: 26
            edges: [[8, 7], [7, 4], [4, 3], [3, 1], [1, 9], [9, 0], [1, 5], [5, 2], [5, 6], [6, 12], [12, 13], [0, 14], [14, 15], [6, 10], [10, 11]]
            glyphs: ["glyphs/phoenician/yod.png", "glyphs/phoenician/nun.png", "glyphs/phoenician/gimel.png", "glyphs/phoenician/aleph.png", "glyphs/phoenician/het.png", "glyphs/phoenician/ayin.png", "glyphs/phoenician/dalet.png", "glyphs/phoenician/taw.png", "glyphs/phoenician/yod.png", "glyphs/phoenician/kaph.png", "glyphs/phoenician/samekh.png", "glyphs/phoenician/samekh.png", "glyphs/phoenician/dalet.png", "glyphs/phoenician/he.png", "glyphs/phoenician/ayin.png", "glyphs/phoenician/waw.png"]
            stars: [
                [-1.46, -9.92],
                [9.42, -0.21],
                [4.29, 12.20],
                [14.87, 0.57],
                [22.17, 3.00],
                [5.94, 4.64],
                [-3.83, 0.64],
                [23.37, 7.77],
                [18.54, 9.97],
                [2.37, -4.30],
                [-14.16, -4.76],
                [-20.93, -4.42],
                [-10.56, 2.78],
                [-21.71, 3.13],
                [-13.38, -9.03],
                [-14.93, -12.13]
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

    Modules.Keyboard {
        id: oskView
        width: root.width
        height: Bar.Osk.keyboardHeight
        y: root.height - root.keyboardOffset
        visible: root.keyboardOffset > 0
        interactive: root.keyboardInteractive
    }
}
