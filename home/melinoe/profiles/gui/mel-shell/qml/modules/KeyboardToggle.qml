import QtQuick
import "../" as Bar

Pill {
    id: root
    color: "transparent"
    hPad: 3
    clickable: true
    implicitWidth: label.implicitWidth + hPad * 2
    signal toggled
    onClicked: toggled()

    PillText {
        id: label
        color: Bar.Colors.text
        text: "\uf11c"
    }
}
