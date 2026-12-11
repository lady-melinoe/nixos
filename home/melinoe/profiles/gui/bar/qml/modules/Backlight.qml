import QtQuick
import Quickshell
import Quickshell.Io
import "../" as Bar

Pill {
    id: root
    color: Bar.Colors.paleViolet
    implicitWidth: label.implicitWidth + hPad * 2

    // Pure 0-100 system state
    property int brightnessPct: 0
    
    readonly property var icons: ["\ue38d", "\ue3c9", "\ue3cb", "\ue3cd", "\ue3ce", "\ue3cf", "\ue3d1", "\ue3d3", "\ue39b"]
    readonly property string icon: icons[Math.min(icons.length - 1, Math.max(0, Math.floor(brightnessPct / 100 * icons.length)))]

    property bool rotationLocked: false
    readonly property string rotationLockIcon: String.fromCodePoint(0xF0478)

    PillText {
        id: label
        text: root.brightnessPct + "% " + root.icon + (root.rotationLocked ? " " + root.rotationLockIcon : "")
    }

    Socket {
        id: rotationSocket
        path: Quickshell.env("XDG_RUNTIME_DIR") + "/hyprmoncfgd.sock"
        connected: true
        onConnectedChanged: {
            if (connected) {
                write(JSON.stringify({ type: "request", protocol_version: 1, id: "bar", method: "subscribe" }) + "\n")
                flush()
            } else {
                root.rotationLocked = false
                rotationReconnect.restart()
            }
        }
        onError: rotationReconnect.restart()
        parser: SplitParser {
            onRead: (line) => {
                let msg
                try { msg = JSON.parse(line) } catch (e) { return }
                const status = msg.type === "event" && msg.event === "status" ? msg.data
                    : msg.type === "response" ? msg.result
                    : null
                if (status)
                    root.rotationLocked = !!(status.rotation && status.rotation.locked)
            }
        }
    }

    Timer {
        id: rotationReconnect
        interval: 5000
        onTriggered: {
            rotationSocket.connected = false
            rotationSocket.connected = true
        }
    }

    // 1. Initial fetch on startup
    Component.onCompleted: initialProc.running = true
    Process {
        id: initialProc
        command: ["brightnessctl", "-m"]
        stdout: StdioCollector {
            onStreamFinished: {
                const fields = text.trim().split(",")
                if (fields.length >= 4) root.brightnessPct = parseInt(fields[3])
                udevWatcher.running = true 
            }
        }
    }

    // 2. Direct Udev Monitor Watcher
    Process {
        id: udevWatcher
        command: ["udevadm", "monitor", "--subsystem=backlight"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: (line) => {
                updateProc.running = true
            }
        }
    }

    Process {
        id: updateProc
        command: ["brightnessctl", "-m"]
        stdout: StdioCollector {
            onStreamFinished: {
                const fields = text.trim().split(",")
                if (fields.length >= 4) {
                    root.brightnessPct = parseInt(fields[3])
                }
            }
        }
    }

    // 3. Dampened scrolling control inputs
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.NoButton
        onWheel: (event) => {
            // angleDelta.y is typically +/- 120 per click on mice, but varies widely on trackpads.
            // Dividing by 240 cuts standard mouse ticks to 0.5% steps, heavily reducing trackpad spikes.
            let delta = event.angleDelta.y / 120
            
            // Ensure we move by at least 1% if there's intentional movement
            if (delta > 0 && delta < 1) delta = 1
            if (delta < 0 && delta > -1) delta = -1
            
            let nextPct = Math.max(0, Math.min(100, root.brightnessPct + Math.round(delta)))
            
            if (nextPct !== root.brightnessPct) {
                root.brightnessPct = nextPct
                
                scrollProc.command = ["brightnessctl", "set", root.brightnessPct + "%"]
                scrollProc.running = true
            }
        }
    }
    
    Process { id: scrollProc }
}
