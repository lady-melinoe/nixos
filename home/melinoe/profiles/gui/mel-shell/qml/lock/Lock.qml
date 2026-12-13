import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pam
import Quickshell.Wayland

Scope {
    id: shell

    property int duration: 2000
    property string phase: "idle"
    property real progress: 0
    property real animFrom: 0
    property real animTo: 0
    property real animDuration: 0
    readonly property bool overlayWanted: phase === "locked" || phase === "releasing" || phase === "opening"
    property bool overlayReady: false

    property string password: ""
    property bool authBusy: false
    property bool authResponded: false
    property string authMessage: ""
    property int authFailures: 0

    readonly property bool acceptingInput: (phase === "closing" || phase === "locked") && !authBusy

    signal authFailed

    function typeKey(event: var): void {
        if (!acceptingInput)
            return;
        if (event.key === Qt.Key_Escape) {
            password = "";
            authMessage = "";
        } else if (event.key === Qt.Key_Backspace) {
            password = (event.modifiers & Qt.ControlModifier) ? "" : password.slice(0, -1);
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            submit();
        } else if (event.text.length > 0 && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127) {
            password += event.text;
            authMessage = "";
        }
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
            requestUnlock();
        } else {
            authMessage = message;
            authFailures += 1;
            authFailed();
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

    onOverlayWantedChanged: {
        overlayReady = false;
        if (overlayWanted)
            overlayWarmup.restart();
    }

    function requestLock(): void {
        if (phase !== "idle")
            return;
        password = "";
        authMessage = "";
        phase = "closing";
        lock.locked = true;
        safetyUnlock.restart();
    }

    function lockNow(): void {
        if (phase === "locked")
            return;
        mover.stop();
        password = "";
        authMessage = "";
        progress = 1;
        phase = "locked";
        lock.locked = true;
        safetyUnlock.restart();
    }

    function requestUnlock(): void {
        if (phase !== "closing" && phase !== "locked")
            return;
        safetyUnlock.stop();
        mover.stop();
        phase = "releasing";
        if (overlayReady)
            release();
    }

    function release(): void {
        lock.locked = false;
        phase = "opening";
        animateTo(0);
    }

    Timer {
        id: overlayWarmup
        interval: 300
        onTriggered: {
            shell.overlayReady = true;
            if (shell.phase === "releasing")
                shell.release();
        }
    }

    onProgressChanged: {
        if (phase === "closing" && progress === 1)
            phase = "locked";
        else if (phase === "opening" && progress === 0)
            phase = "idle";
    }

    function animateTo(target: real): void {
        mover.stop();
        animFrom = progress;
        animTo = target;
        animDuration = duration * Math.abs(target - progress);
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
            const t = Math.min(1, elapsedTime * 1000 / shell.animDuration);
            if (t >= 1) {
                stop();
                shell.progress = shell.animTo;
                return;
            }
            shell.progress = shell.animFrom + (shell.animTo - shell.animFrom) * shell.ease(t);
        }
    }

    Timer {
        id: safetyUnlock
        interval: 60000
        onTriggered: {
            console.warn("safety unlock");
            shell.requestUnlock();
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

        function state(): string {
            return shell.phase + (lock.locked ? " locked" : " unlocked") + (lock.secure ? " secure" : "");
        }
    }

    WlSessionLock {
        id: lock

        onSecureStateChanged: {
            if (secure && shell.phase === "closing")
                shell.animateTo(1);
        }

        WlSessionLockSurface {
            color: "transparent"

            LockSurface {
                anchors.fill: parent
                focus: true
                interactive: false
                progress: shell.progress

                Keys.onPressed: event => {
                    shell.typeKey(event);
                    event.accepted = true;
                }
            }

            PasswordDots {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Math.round(parent.height * 0.08)
                lock: shell
            }
        }
    }

    Variants {
        model: shell.overlayWanted ? Quickshell.screens : []

        PanelWindow {
            required property var modelData

            screen: modelData
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "melinoe-lock-release"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            mask: Region {
                Region {
                    item: overlaySurface.leftDoor
                }
                Region {
                    item: overlaySurface.rightDoor
                }
            }

            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }

            LockSurface {
                id: overlaySurface
                anchors.fill: parent
                progress: shell.progress
            }
        }
    }
}
