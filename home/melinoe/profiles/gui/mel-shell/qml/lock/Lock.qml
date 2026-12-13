import QtQuick
import Quickshell
import Quickshell.Io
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

    onOverlayWantedChanged: {
        overlayReady = false;
        if (overlayWanted)
            overlayWarmup.restart();
    }

    function requestLock(): void {
        if (phase !== "idle")
            return;
        phase = "closing";
        lock.locked = true;
        safetyUnlock.restart();
    }

    function lockNow(): void {
        if (phase === "locked")
            return;
        mover.stop();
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

        function unlock(): void {
            shell.requestUnlock();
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
                    if (event.key === Qt.Key_Escape)
                        shell.requestUnlock();
                }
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
