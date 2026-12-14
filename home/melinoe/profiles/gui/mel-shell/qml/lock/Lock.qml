import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pam
import Quickshell.Wayland
import "../" as Bar

Scope {
    id: shell

    property int duration: 2000
    property real doorSlow: 1
    property int closeDuration: 1000
    property int unlockPause: 1100
    property int flashRise: 280
    property int flashDim: 1320
    property int failRise: 220
    property int failDim: 1500
    property real glow: 0
    property real reveal: 0
    property real starGlow: 0
    property int keyCount: 0
    property bool lockedOut: false
    property bool capsLock: false
    property real clearGlow: 0
    property bool fingerprintActive: false
    property real fingerprintGlow: fingerprintActive ? 1 : 0

    Behavior on fingerprintGlow {
        NumberAnimation {
            duration: 350
            easing.type: Easing.OutCubic
        }
    }

    property real fingerprintPulse: 0.4

    SequentialAnimation on fingerprintPulse {
        running: shell.fingerprintActive
        loops: Animation.Infinite

        NumberAnimation {
            to: 0.15
            duration: 1500
            easing.type: Easing.InOutSine
        }
        NumberAnimation {
            to: 0.4
            duration: 1500
            easing.type: Easing.InOutSine
        }
    }

    property color clearGlowColor: "#4F8CFF"
    property color unlockGlowColor: "#D9C4FF"
    property color failGlowColor: "#FF6B8B"
    property color glowColor: unlockGlowColor
    property string phase: "idle"
    property real progress: 0
    property real animFrom: 0
    property real animTo: 0
    property real animDuration: 0
    readonly property bool doorsShown: phase === "closing" || phase === "releasing" || phase === "opening" || doorHold.running
    readonly property bool doorsWanted: doorsShown || phase === "flashing"
    property bool doorsWarm: false

    property string password: ""
    property bool authBusy: false
    property bool authResponded: false
    property string authMessage: ""
    property int authFailures: 0

    readonly property bool acceptingInput: (phase === "closing" || phase === "locked") && !authBusy && !failAnim.running

    signal authFailed

    function typeKey(event: var): void {
        if (event.key === Qt.Key_CapsLock)
            capsCheck.restart();
        if (event.key === Qt.Key_Escape)
            pressEscape();
        else if (event.key === Qt.Key_Backspace)
            pressBackspace(event.modifiers & Qt.ControlModifier);
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
            pressEnter();
        else if (event.text.length > 0 && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127)
            typeText(event.text);
    }

    function pressEscape(): void {
        if (!acceptingInput)
            return;
        password = "";
        authMessage = "";
        clearAnim.restart();
    }

    function pressBackspace(all: bool): void {
        if (!acceptingInput)
            return;
        if (password.length === 0) {
            authMessage = "";
            clearAnim.restart();
        } else {
            password = all ? "" : password.slice(0, -1);
            keyCount++;
        }
    }

    function pressEnter(): void {
        if (!acceptingInput)
            return;
        if (password.length === 0)
            startFingerprint();
        else
            submit();
    }

    function startFingerprint(): void {
        if (!acceptingInput)
            return;
        fingerprintTimeout.restart();
        if (fingerprintActive)
            return;
        fingerprintPulse = 0.4;
        fingerprintActive = true;
        if (!fprint.start())
            stopFingerprint();
    }

    function stopFingerprint(): void {
        fingerprintTimeout.stop();
        if (!fingerprintActive)
            return;
        fingerprintActive = false;
        fprint.abort();
    }

    Timer {
        id: fingerprintTimeout
        interval: 15000
        onTriggered: shell.stopFingerprint()
    }

    PamContext {
        id: fprint

        config: "mel-shell-fprint"

        onPamMessage: {
            if (shell.fingerprintActive && messageIsError && !failAnim.running) {
                glowAnim.stop();
                shell.glowColor = shell.failGlowColor;
                failAnim.restart();
            }
        }

        onCompleted: result => {
            if (!shell.fingerprintActive)
                return;
            shell.fingerprintActive = false;
            fingerprintTimeout.stop();
            if (result === PamResult.Success)
                shell.authFinished(true, "");
        }

        onError: error => {
            shell.fingerprintActive = false;
            fingerprintTimeout.stop();
        }
    }

    function typeText(text: string): void {
        if (!acceptingInput)
            return;
        password += text;
        keyCount++;
        authMessage = "";
    }

    function submit(): void {
        if (password.length === 0 || authBusy)
            return;
        authBusy = true;
        authResponded = false;
        if (!pam.start())
            authFinished(false, "couldn't start authentication");
    }

    function authFinished(ok: bool, message: string): void {
        password = "";
        authBusy = false;
        if (ok) {
            authMessage = "";
            authFailures = 0;
            lockedOut = false;
            flashUnlock();
        } else {
            authMessage = message;
            authFailures += 1;
            lockedOut = message === "too many attempts";
            glowAnim.stop();
            glowColor = failGlowColor;
            failAnim.restart();
            authFailed();
        }
    }

    property int elementTaps: 0

    function tapElement(): void {
        if (elementTaps === 0)
            tapReset.restart();
        elementTaps++;
        if (elementTaps >= 3) {
            elementTaps = 0;
            tapReset.stop();
            Bar.Osk.toggle();
        }
    }

    Timer {
        id: tapReset
        interval: 3000
        onTriggered: shell.elementTaps = 0
    }

    Process {
        id: capsProc
        command: ["sh", "-c", "cat /sys/class/leds/*::capslock/brightness 2>/dev/null"]
        stdout: StdioCollector {
            onStreamFinished: {
                shell.capsLock = text.split("\n").some(l => parseInt(l) > 0);
                Bar.Osk.caps = shell.capsLock;
            }
        }
    }

    Timer {
        id: capsCheck
        interval: 40
        onTriggered: {
            if (!capsProc.running)
                capsProc.running = true;
        }
    }

    PamContext {
        id: pam

        config: "mel-shell"

        onPamMessage: {
            if (!responseRequired)
                return;
            if (shell.authResponded) {
                abort();
                shell.authFinished(false, message);
                return;
            }
            shell.authResponded = true;
            respond(shell.password);
        }

        onCompleted: result => {
            if (result === PamResult.Success)
                shell.authFinished(true, "");
            else if (result === PamResult.MaxTries)
                shell.authFinished(false, "too many attempts");
            else
                shell.authFinished(false, "wrong password");
        }

        onError: error => shell.authFinished(false, PamError.toString(error))
    }

    onPhaseChanged: {
        if (phase === "closing" || phase === "locked")
            capsCheck.restart();
    }

    onDoorsWantedChanged: {
        doorsWarm = false;
        if (doorsWanted)
            doorWarmup.restart();
    }

    function startClose(): void {
        if (phase === "closing" && lock.secure && doorsWarm && !mover.running && progress < 1)
            animateTo(1);
    }


    function requestLock(): void {
        if (phase !== "idle")
            return;
        stopFingerprint();
        password = "";
        authMessage = "";
        phase = "closing";
        reveal = 0;
        lock.locked = true;
    }

    function lockNow(): void {
        stopFingerprint();
        if (phase === "locked")
            return;
        mover.stop();
        password = "";
        authMessage = "";
        progress = 1;
        phase = "locked";
        reveal = 0;
        lock.locked = true;
    }

    function flashUnlock(): void {
        if (phase !== "closing" && phase !== "locked")
            return;
        stopFingerprint();
        mover.stop();
        phase = "flashing";
        failAnim.stop();
        glowColor = unlockGlowColor;
        glowAnim.restart();
        unlockDelay.restart();
    }

    function requestUnlock(): void {
        if (phase !== "closing" && phase !== "locked" && phase !== "flashing")
            return;
        mover.stop();
        phase = "releasing";
        if (doorsWarm)
            release();
    }

    function release(): void {
        lock.locked = false;
        phase = "opening";
        animateTo(0);
    }

    SequentialAnimation {
        id: glowAnim

        ParallelAnimation {
            NumberAnimation {
                target: shell
                properties: "glow,starGlow"
                from: 0
                to: 1
                duration: shell.flashRise
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: shell
                property: "reveal"
                from: 0
                to: 1
                duration: shell.flashRise
                easing.type: Easing.InQuad
            }
        }
        NumberAnimation {
            target: shell
            properties: "glow,starGlow"
            to: 0
            duration: shell.flashDim
            easing.type: Easing.OutQuad
        }
    }

    SequentialAnimation {
        id: clearAnim

        NumberAnimation {
            target: shell
            property: "clearGlow"
            to: 1
            duration: 90
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: shell
            property: "clearGlow"
            to: 0
            duration: 600
            easing.type: Easing.OutQuad
        }
    }

    SequentialAnimation {
        id: failAnim

        NumberAnimation {
            target: shell
            property: "glow"
            to: 1
            duration: shell.failRise
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: shell
            property: "glow"
            to: 0
            duration: shell.failDim
            easing.type: Easing.OutQuad
        }
    }

    Timer {
        id: unlockDelay
        interval: shell.unlockPause
        onTriggered: shell.requestUnlock()
    }

    Timer {
        id: doorWarmup
        interval: 300
        onTriggered: {
            shell.doorsWarm = true;
            if (shell.phase === "releasing")
                shell.release();
            else
                shell.startClose();
        }
    }

    Timer {
        id: doorHold
        interval: 150
    }

    onProgressChanged: {
        if (phase === "closing" && progress === 1) {
            doorHold.restart();
            phase = "locked";
        }
        else if (phase === "opening" && progress === 0)
            phase = "idle";
    }

    property var frameLog: []
    property var frameHistory: []
    property string frameClock: ""

    function finishFrameLog(): void {
        if (frameLog.length === 0)
            return;
        const record = {
            direction: animTo > animFrom ? "close" : "open",
            duration: Math.round(animDuration),
            clock: frameClock,
            frames: frameLog
        };
        frameHistory = frameHistory.concat([record]).slice(-12);
        frameLog = [];
    }

    function animateTo(target: real): void {
        mover.stop();
        finishFrameLog();
        frameClock = "";
        gpuClock.running = true;
        animFrom = progress;
        animTo = target;
        animDuration = (target > progress ? closeDuration : duration) * doorSlow * Math.abs(target - progress);
        if (animDuration <= 0) {
            progress = target;
            return;
        }
        mover.restart();
    }

    function ease(t: real): real {
        return t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
    }

    FrameAnimation {
        id: mover

        onTriggered: {
            shell.frameLog.push(Math.round(frameTime * 10000) / 10);
            const t = Math.min(1, elapsedTime * 1000 / shell.animDuration);
            if (t >= 1) {
                stop();
                shell.progress = shell.animTo;
                shell.finishFrameLog();
                return;
            }
            shell.progress = shell.animFrom + (shell.animTo - shell.animFrom) * shell.ease(t);
        }
    }

    Process {
        id: gpuClock
        command: ["sh", "-c", "grep -h '[*]' /sys/class/drm/card*/device/pp_dpm_sclk"]
        stdout: StdioCollector {
            onStreamFinished: shell.frameClock = text.trim()
        }
    }

    PersistentProperties {
        reloadableId: "melShellBoot"
        property bool booted: false

        onLoaded: {
            if (!booted && Quickshell.env("MEL_SHELL_LOCKED") === "1")
                shell.lockNow();
            booted = true;
        }
    }

    IpcHandler {
        target: "lock"

        function lock(): void {
            shell.requestLock();
        }

        function lockNow(): void {
            shell.lockNow();
        }

        function unlock(): void {
            shell.flashUnlock();
        }

        function slow(factor: real): void {
            shell.doorSlow = factor > 0 ? factor : 1;
        }

        function frames(): string {
            return shell.frameHistory.map(r => {
                const sorted = r.frames.slice(1).sort((a, b) => a - b);
                const median = sorted.length ? sorted[Math.floor(sorted.length / 2)] : 0;
                const late = r.frames.map((f, i) => [i, f]).filter(x => x[0] > 0 && x[1] > median * 1.5);
                return r.direction + " " + r.duration + "ms gpu=" + r.clock + " frames=" + r.frames.length + " median=" + median + " max=" + Math.max(...r.frames.slice(1)) + " late=" + JSON.stringify(late);
            }).join("\n");
        }

        function state(): string {
            return shell.phase + (lock.locked ? " locked" : " unlocked") + (lock.secure ? " secure" : "");
        }
    }

    WlSessionLock {
        id: lock

        onSecureStateChanged: {
            if (secure)
                shell.startClose();
        }

        WlSessionLockSurface {
            id: lockWindow
            color: shell.progress === 1 ? "#240844" : "transparent"

            LockSurface {
                anchors.fill: parent
                visible: shell.progress === 1
                focus: true
                interactive: false
                progress: 1
                glow: shell.glow
                glowColor: shell.glowColor
                reveal: shell.reveal
                starGlow: shell.starGlow
                keyCount: shell.keyCount
                lockedOut: shell.lockedOut
                capsLock: shell.capsLock
                keyColor: shell.unlockGlowColor
                clearGlow: shell.clearGlow
                clearGlowColor: shell.clearGlowColor
                fingerprint: shell.fingerprintGlow * shell.fingerprintPulse
                showKeyboard: lockWindow.screen?.name === Bar.Osk.screen?.name
                onElementTapped: shell.tapElement()
                onCentreTapped: shell.startFingerprint()

                Keys.onPressed: event => {
                    shell.typeKey(event);
                    event.accepted = true;
                }

                Keys.onReleased: event => {
                    if (event.key === Qt.Key_CapsLock)
                        capsCheck.restart();
                }
            }
        }
    }

    Binding {
        target: Bar.Osk
        property: "direct"
        value: shell.phase !== "idle" && shell.phase !== "opening"
    }

    Connections {
        target: Bar.Osk
        enabled: Bar.Osk.direct

        function onTyped(text: string): void {
            shell.typeText(text);
        }

        function onSpecial(key: string, ctrl: bool): void {
            if (key === "backspace")
                shell.pressBackspace(ctrl);
            else if (key === "enter")
                shell.pressEnter();
            else if (key === "esc")
                shell.pressEscape();
        }
    }

    Variants {
        model: {
            const doors = [];
            if (shell.doorsWanted) {
                for (const screen of Quickshell.screens) {
                    doors.push({ screen: screen, side: 0 });
                    doors.push({ screen: screen, side: 1 });
                }
            }
            return doors;
        }

        PanelWindow {
            id: door

            required property var modelData
            readonly property bool isRight: modelData.side === 1
            readonly property real leftWidth: Math.floor(modelData.screen.width / 2)
            readonly property real rightWidth: modelData.screen.width - leftWidth
            readonly property real rawProgress: shell.phase === "closing" && shell.progress === 0 ? 0.001 : shell.progress
            readonly property int travel: Math.round(leftWidth * (1 - rawProgress))
            readonly property real doorProgress: 1 - travel / leftWidth
            readonly property real windowX: isRight ? leftWidth + travel : -travel

            screen: modelData.screen
            color: shell.doorsShown ? "#240844" : "transparent"
            exclusionMode: ExclusionMode.Ignore
            implicitWidth: isRight ? rightWidth : leftWidth
            margins.left: isRight ? 0 : -travel
            margins.right: isRight ? -travel : 0
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "melinoe-lock-door"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            mask: Region {
                width: shell.doorsShown ? door.width : 0
                height: door.height
            }

            anchors {
                top: true
                bottom: true
                left: !door.isRight
                right: door.isRight
            }

            LockSurface {
                readonly property bool live: shell.doorsShown

                x: -door.windowX
                width: door.modelData.screen.width
                height: door.modelData.screen.height
                opacity: live ? 1 : 0.004
                progress: door.doorProgress
                glow: live ? shell.glow : 0
                glowColor: shell.glowColor
                reveal: shell.reveal
                starGlow: live ? shell.starGlow : 0
                keyCount: shell.keyCount
                lockedOut: shell.lockedOut
                capsLock: shell.capsLock
                keyColor: shell.unlockGlowColor
                clearGlow: live ? shell.clearGlow : 0
                clearGlowColor: shell.clearGlowColor
                fingerprint: live ? shell.fingerprintGlow * shell.fingerprintPulse : 0
                showKeyboard: door.modelData.screen.name === Bar.Osk.screen?.name
                onElementTapped: shell.tapElement()
                onCentreTapped: shell.startFingerprint()
            }
        }
    }
}
