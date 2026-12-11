import QtQuick
import Quickshell.Io
import Quickshell.Services.Pipewire
import "../" as Bar

Pill {
    id: root

    readonly property var sink: Pipewire.defaultAudioSink
    readonly property var source: Pipewire.defaultAudioSource
    readonly property real sinkVolume: sink && sink.audio ? sink.audio.volume : 0
    property real scrollTarget: -1
    readonly property real volume: scrollTarget >= 0 ? scrollTarget : sinkVolume
    readonly property real step: 0.005
    readonly property bool muted: sink && sink.audio ? sink.audio.muted : false
    readonly property real micVolume: source && source.audio ? source.audio.volume : 0
    readonly property bool micMuted: source && source.audio ? source.audio.muted : false

    color: muted ? Bar.Colors.darkText : Bar.Colors.lavender
    clickable: true
    implicitWidth: label.implicitWidth + hPad * 2
    onClicked: launchProc.running = true

    PwObjectTracker { objects: [root.sink, root.source] }

    PillText {
        id: label
        text: (root.muted ? "\ueee8" : Math.round(Math.round(root.volume / root.step) * root.step * 100) + "% " + root.icon)
            + (root.source
                ? "  " + (root.micMuted ? "\uf131" : "\uf130 " + Math.round(root.micVolume * 100) + "%")
                : "")
    }

    readonly property string icon: {
        if (volume > 0.6) return "\uf028"
        if (volume > 0) return "\uf027"
        return "\uf026"
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.NoButton
        onWheel: (event) => {
            if (!root.sink || !root.sink.audio || event.angleDelta.y === 0) return
            const steps = Math.round(root.volume / root.step) + (event.angleDelta.y > 0 ? 1 : -1)
            const next = Math.max(0, Math.min(1, steps * root.step))
            root.scrollTarget = next
            root.sink.audio.volume = next
            scrollSettle.restart()
        }
    }

    Timer {
        id: scrollSettle
        interval: 500
        onTriggered: root.scrollTarget = -1
    }

    Process { id: launchProc; command: ["ghostty", "--command=pulsemixer"] }
}
