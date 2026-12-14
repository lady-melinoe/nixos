pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    property bool open: false
    property real shown: open ? 1 : 0
    readonly property real keyboardHeight: 256
    readonly property var screen: Quickshell.screens.find(s => s.name === "eDP-1") ?? Quickshell.screens[0]

    property int page: 0
    property bool caps: false
    property var latched: ({})
    property bool direct: false

    signal typed(string text)
    signal special(string key, bool ctrl)

    readonly property var modKeys: ({ shift: "shift", ctrl: "ctrl", alt: "alt", super: "super" })

    Behavior on shown {
        NumberAnimation {
            duration: 220
            easing.type: Easing.OutCubic
        }
    }

    function toggle(): void {
        open = !open;
    }

    onOpenChanged: {
        if (open) {
            dotool.running = true;
        } else {
            latched = {};
            page = 0;
        }
    }

    function isLetter(key) {
        return key.label.length === 1 && key.label.toLowerCase() !== key.label.toUpperCase();
    }

    function showsShifted(key) {
        return isLetter(key) ? (latched.shift === true) !== caps : latched.shift === true;
    }

    function send(line) {
        if (!dotool.running)
            dotool.running = true;
        dotool.write(line + "\n");
    }

    function pressDirect(key) {
        if (key.key === "backspace" || key.key === "enter" || key.key === "esc")
            special(key.key, latched.ctrl === true);
        else if (key.key === "space")
            typed(" ");
        else if (key.label.length === 1 && !latched.ctrl && !latched.alt && !latched.super)
            typed(showsShifted(key) ? key.shifted : key.label);
    }

    function press(key) {
        if (key.action === "key") {
            if (direct) {
                pressDirect(key);
            } else {
                const chord = Object.keys(latched).filter(m => latched[m]).map(m => modKeys[m]);
                if (key.shift && chord.indexOf("shift") < 0)
                    chord.push("shift");
                chord.push(key.key);
                send("key " + chord.join("+"));
            }
            latched = {};
        } else if (key.action === "mod") {
            const next = Object.assign({}, latched);
            next[key.key] = !next[key.key];
            latched = next;
        } else if (key.action === "caps") {
            caps = !caps;
            send("key capslock");
        } else if (key.action === "compose") {
            if (direct) {
                typed(key.label);
            } else {
                send("key compose");
                send("type " + key.seq);
            }
            latched = {};
        } else if (key.action === "layer") {
            page = key.target;
        } else if (key.action === "hide") {
            open = false;
        }
    }

    Process {
        id: dotool
        command: ["dotool"]
        stdinEnabled: true
    }
}
