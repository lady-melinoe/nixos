//@ pragma UseQApplication
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import "modules" as Modules
import "." as Bar
import "lock" as Lock

ShellRoot {
    Lock.Lock {}

    PanelWindow {
        id: panel
        WlrLayershell.namespace: "bar"
        screen: Bar.Osk.screen

        readonly property real barHeight: 36

        anchors {
            left: true
            right: true
            bottom: true
        }

        implicitHeight: barHeight + Bar.Osk.keyboardHeight
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: barHeight + (Bar.Osk.open ? Bar.Osk.keyboardHeight : 0)
        color: "transparent"

        mask: Region {
            item: visibleArea
        }

        Item {
            id: visibleArea
            anchors.top: bar.top
            anchors.bottom: parent.bottom
            width: parent.width
        }

        Item {
            id: bar
            width: parent.width
            height: panel.barHeight
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Bar.Osk.keyboardHeight * Bar.Osk.shown

            Rectangle {
                anchors.fill: parent
                color: Bar.Colors.bg
            }

            RowLayout {
                id: leftModules
                anchors.left: parent.left
                anchors.leftMargin: 3
                anchors.verticalCenter: parent.verticalCenter
                spacing: 4

                Modules.KeyboardToggle {
                    onToggled: Bar.Osk.toggle()
                }
                Modules.Network {}
                Modules.Bluetooth {}
                Modules.Pulseaudio {}
                Modules.Backlight {}
            }

            Modules.HyprlandWindow {
                anchors.centerIn: parent
                maxWidth: panel.width - 2 * (Math.max(
                    leftModules.x + leftModules.width,
                    panel.width - rightModules.x
                ) + 4)
            }

            RowLayout {
                id: rightModules
                anchors.right: parent.right
                anchors.rightMargin: 3
                anchors.verticalCenter: parent.verticalCenter
                spacing: 4

                Modules.Tray { panelWindow: panel }
                Modules.Temperature {}
                Modules.Cpu {}
                Modules.Battery {}
                Modules.Clock {}
                Modules.PowerMenu {}
            }
        }

        Modules.Keyboard {
            anchors.top: bar.bottom
            width: parent.width
            height: Bar.Osk.keyboardHeight
            visible: Bar.Osk.shown > 0
        }
    }

    IpcHandler {
        target: "osk"

        function toggle(): void {
            Bar.Osk.toggle();
        }

        function open(): void {
            Bar.Osk.open = true;
        }

        function close(): void {
            Bar.Osk.open = false;
        }
    }
}
