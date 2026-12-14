import QtQuick
import "../" as Bar

Item {
    id: root

    property bool interactive: true
    property real border: 2

    readonly property var schemes: [
        { bg: "#21222c", key: "#44475a", high: "#bd93f9", text: "#f8f8f2", textPress: "#282a36" },
        { bg: "#21222c", key: "#282a36", high: "#ff79c6", text: "#bd93f9", textPress: "#282a36" },
        { bg: "#21222c", key: "#282a36", high: "#50fa7b", text: "#ff79c6", textPress: "#282a36" }
    ]

    function k(label, shifted, width, key, scheme) {
        return { label: label, shifted: shifted, width: width, action: "key", key: key, scheme: scheme ?? 0 };
    }
    function s(label, width, key, scheme) {
        return { label: label, shifted: label, width: width, action: "key", key: key, scheme: scheme ?? 1 };
    }
    function sh(label, key) {
        return { label: label, shifted: label, width: 1, action: "key", key: key, shift: true, scheme: 0 };
    }
    function mod(label, shifted, width, key) {
        return { label: label, shifted: shifted, width: width, action: "mod", key: key, scheme: 1 };
    }
    function act(label, width, action, scheme, extra) {
        return Object.assign({ label: label, shifted: label, width: width, action: action, scheme: scheme }, extra ?? {});
    }

    readonly property var layers: [
        [
            [k("`", "~", 1, "grave"), k("1", "!", 1, "1"), k("2", "@", 1, "2"), k("3", "#", 1, "3"), k("4", "$", 1, "4"), k("5", "%", 1, "5"), k("6", "^", 1, "6"), k("7", "&", 1, "7"), k("8", "*", 1, "8"), k("9", "(", 1, "9"), k("0", ")", 1, "0"), k("-", "_", 1, "minus"), k("=", "+", 1, "equal"), s("⌫", 2, "backspace")],
            [s("Tab", 1.5, "tab"), k("q", "Q", 1, "q"), k("w", "W", 1, "w"), k("e", "E", 1, "e"), k("r", "R", 1, "r"), k("t", "T", 1, "t"), k("y", "Y", 1, "y"), k("u", "U", 1, "u"), k("i", "I", 1, "i"), k("o", "O", 1, "o"), k("p", "P", 1, "p"), k("[", "{", 1, "leftbrace"), k("]", "}", 1, "rightbrace"), k("\\", "|", 1.5, "backslash")],
            [s("Esc", 1.75, "esc"), k("a", "A", 1, "a"), k("s", "S", 1, "s"), k("d", "D", 1, "d"), k("f", "F", 1, "f"), k("g", "G", 1, "g"), k("h", "H", 1, "h"), k("j", "J", 1, "j"), k("k", "K", 1, "k"), k("l", "L", 1, "l"), k(";", ":", 1, "semicolon"), k("'", "\"", 1, "apostrophe"), s("⏎", 2.25, "enter", 2)],
            [act("⇪", 0.375, "caps", 1), mod("⇧", "⇫", 1.625, "shift"), k("z", "Z", 1, "z"), k("x", "X", 1, "x"), k("c", "C", 1, "c"), k("v", "V", 1, "v"), k("b", "B", 1, "b"), k("n", "N", 1, "n"), k("m", "M", 1, "m"), k(",", "<", 1, "comma"), k(".", ">", 1, "dot"), k("/", "?", 1, "slash"), mod("⇧", "⇫", 1, "shift"), s("↑", 1, "up"), s("Del", 1, "delete")],
            [act("Sym", 0.75, "layer", 2, { target: 1 }), mod("Ctrl", "Ctrl", 1.5, "ctrl"), mod("Sup", "Sup", 1, "super"), mod("Alt", "Alt", 1, "alt"), k("", "", 6.75, "space"), act("▾", 1, "hide", 2), s("←", 1, "left"), s("↓", 1, "down"), s("→", 1, "right")]
        ],
        [
            [s("Esc", 1.5, "esc"), s("F1", 1, "f1"), s("F2", 1, "f2"), s("F3", 1, "f3"), s("F4", 1, "f4"), s("F5", 1, "f5"), s("F6", 1, "f6"), s("F7", 1, "f7"), s("F8", 1, "f8"), s("F9", 1, "f9"), s("F10", 1, "f10"), s("F11", 1, "f11"), s("F12", 1, "f12"), s("Del", 1.5, "delete")],
            [sh("!", "1"), sh("@", "2"), sh("#", "3"), sh("$", "4"), sh("%", "5"), sh("^", "6"), sh("&", "7"), sh("*", "8"), sh("(", "9"), sh(")", "0"), sh("_", "minus"), sh("+", "equal"), sh("|", "backslash"), s("⌫", 2, "backspace")],
            [s("Tab", 1.5, "tab"), sh("~", "grave"), k("`", "`", 1, "grave"), sh("{", "leftbrace"), sh("}", "rightbrace"), k("[", "[", 1, "leftbrace"), k("]", "]", 1, "rightbrace"), sh("<", "comma"), sh(">", "dot"), sh("\"", "apostrophe"), k("'", "'", 1, "apostrophe"), sh(":", "semicolon"), k(";", ";", 1, "semicolon"), s("⏎", 1.5, "enter", 2)],
            [s("PgUp", 1.5, "pageup"), k("-", "-", 1, "minus"), k("=", "=", 1, "equal"), k("\\", "\\", 1, "backslash"), k("/", "/", 1, "slash"), sh("?", "slash"), k(",", ",", 1, "comma"), k(".", ".", 1, "dot"), act("€", 1, "compose", 0, { seq: "=e" }), act("£", 1, "compose", 0, { seq: "L-" }), act("°", 1, "compose", 0, { seq: "oo" }), s("PgDn", 1.5, "pagedown"), s("↑", 1, "up"), s("Ins", 1, "insert")],
            [act("Abc", 1.5, "layer", 2, { target: 0 }), mod("Ctrl", "Ctrl", 1.5, "ctrl"), mod("Sup", "Sup", 1, "super"), mod("Alt", "Alt", 1, "alt"), k("", "", 4, "space"), s("Home", 1.5, "home"), s("End", 1.5, "end"), s("←", 1, "left"), s("↓", 1, "down"), s("→", 1, "right")]
        ]
    ]

    readonly property var rows: layers[Bar.Osk.page]
    readonly property real unit: width / 15
    readonly property real rowHeight: height / rows.length

    Rectangle {
        anchors.fill: parent
        color: root.schemes[0].bg
    }

    Repeater {
        model: root.rows.length

        Item {
            id: row

            required property int index
            readonly property var keys: root.rows[index]

            y: index * root.rowHeight
            width: root.width
            height: root.rowHeight

            Repeater {
                model: row.keys.length

                Item {
                    id: cell

                    required property int index
                    readonly property var key: row.keys[index]
                    readonly property var scheme: root.schemes[key.scheme]
                    readonly property bool latchedOn: (key.action === "mod" && Bar.Osk.latched[key.key] === true) || (key.action === "caps" && Bar.Osk.caps)
                    readonly property bool lit: area.pressed || latchedOn

                    x: {
                        let sum = 0;
                        for (let i = 0; i < index; i++)
                            sum += row.keys[i].width;
                        return sum * root.unit;
                    }
                    width: key.width * root.unit
                    height: row.height

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: root.border
                        radius: 8
                        color: cell.lit ? cell.scheme.high : cell.scheme.key

                        Text {
                            anchors.centerIn: parent
                            text: Bar.Osk.showsShifted(cell.key) ? cell.key.shifted : cell.key.label
                            color: cell.lit ? cell.scheme.textPress : cell.scheme.text
                            font.family: "Sans"
                            font.pointSize: 16
                        }
                    }

                    MouseArea {
                        id: area
                        anchors.fill: parent
                        enabled: root.interactive
                        onPressed: Bar.Osk.press(cell.key)
                    }
                }
            }
        }
    }
}
