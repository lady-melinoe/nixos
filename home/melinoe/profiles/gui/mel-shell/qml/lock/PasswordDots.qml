import QtQuick

Item {
    id: root

    required property var lock

    property color dotColor: "#E8E0FF"
    property color errorColor: "#FF6B8B"
    property int maxDots: 32
    property real dotSize: 12
    property real shakeOffset: 0
    property bool showError: false

    implicitWidth: Math.max(dots.width, message.implicitWidth)
    implicitHeight: dotSize + 16 + message.implicitHeight

    Connections {
        target: root.lock

        function onAuthFailed(): void {
            root.showError = true;
            shake.restart();
        }

        function onPasswordChanged(): void {
            if (root.lock.password.length > 0)
                root.showError = false;
        }
    }

    Row {
        id: dots

        anchors.horizontalCenter: parent.horizontalCenter
        anchors.horizontalCenterOffset: root.shakeOffset
        spacing: root.dotSize * 0.75
        opacity: root.lock.authBusy ? 0.4 : 1

        Behavior on opacity {
            NumberAnimation {
                duration: 150
            }
        }

        Repeater {
            model: root.showError ? 6 : Math.min(root.lock.password.length, root.maxDots)

            Rectangle {
                width: root.dotSize
                height: root.dotSize
                radius: root.dotSize / 2
                color: root.showError ? root.errorColor : root.dotColor
                scale: 0

                Component.onCompleted: scale = 1

                Behavior on scale {
                    NumberAnimation {
                        duration: 120
                        easing.type: Easing.OutBack
                    }
                }
            }
        }
    }

    Text {
        id: message

        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: dots.bottom
        anchors.topMargin: 16
        text: root.lock.authMessage
        color: root.errorColor
        opacity: text.length > 0 ? 0.9 : 0
        font.pixelSize: 18

        Behavior on opacity {
            NumberAnimation {
                duration: 150
            }
        }
    }

    SequentialAnimation {
        id: shake

        NumberAnimation { target: root; property: "shakeOffset"; to: -14; duration: 45; easing.type: Easing.OutQuad }
        NumberAnimation { target: root; property: "shakeOffset"; to: 12; duration: 70; easing.type: Easing.InOutQuad }
        NumberAnimation { target: root; property: "shakeOffset"; to: -8; duration: 60; easing.type: Easing.InOutQuad }
        NumberAnimation { target: root; property: "shakeOffset"; to: 4; duration: 50; easing.type: Easing.InOutQuad }
        NumberAnimation { target: root; property: "shakeOffset"; to: 0; duration: 40; easing.type: Easing.OutQuad }
        PauseAnimation { duration: 700 }
        ScriptAction { script: root.showError = false }
    }
}
