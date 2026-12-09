import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets
import qs.Modules.Plugins
import "./ui"

// Bar icon + popout. All state and the overlay live in the daemon (DuxOcrService.qml).
PluginComponent {
    id: root

    readonly property var svc: PluginService.pluginDaemonInstances["duxOcr"] ?? null
    readonly property bool busy: !!svc && svc.busy

    function setting(key, fallback) {
        const v = pluginData ? pluginData[key] : undefined;
        return (v === undefined || v === null || v === "") ? fallback : v;
    }

    popoutWidth: svc ? svc.panelSize.w : 680
    popoutHeight: svc ? svc.panelSize.h : 820

    // Overlay mode: the icon toggles the centred overlay instead of the popout.
    pillClickAction: root.setting("displayMode", "popout") === "overlay" ? (() => {
            if (root.svc)
                root.svc.toggleUi();
        }) : null

    function openPopout() {
        if (!interactionActive && !pillClickAction)
            triggerPopout();
    }

    pillRightClickAction: () => {
        const action = root.setting("rightClickAction", "region");
        if (!root.svc)
            return;
        if (action === "popout") {
            root.svc.showUi();
            return;
        }
        root.svc.scan(action, {
            "shortcut": false,
            "showPopout": root.setting("openPopoutAfterQuickScan", false),
            "reopen": root.setting("openPopoutAfterQuickScan", false)
        });
    }

    onSvcChanged: {
        if (svc)
            svc.registerWidget(root);
    }
    Component.onCompleted: {
        if (svc)
            svc.registerWidget(root);
    }
    Component.onDestruction: {
        if (svc)
            svc.unregisterWidget(root);
    }

    Connections {
        target: root.svc
        function onPopoutRequested() {
            if (root.svc.preferredWidget() === root)
                root.openPopout();
        }
        function onClosePopoutsRequested() {
            if (root.interactionActive)
                root.closePopout();
        }
    }

    // ------------------------------------------------------------- pill
    component PillContent: Item {
        id: pill
        property bool vertical: false
        property bool draggingOver: false
        implicitWidth: root.iconSize
        implicitHeight: root.iconSize

        DuxIcon {
            anchors.centerIn: parent
            size: root.iconSize
            color: pill.draggingOver || root.busy || (root.svc && root.svc.overlayVisible) ? Theme.primary : Theme.widgetIconColor
            scale: pill.draggingOver ? 1.2 : 1.0
            opacity: root.busy ? 0.35 : 1
            Behavior on scale {
                NumberAnimation {
                    duration: 180
                    easing.type: Easing.OutBack
                }
            }
        }
        DSpinner {
            anchors.centerIn: parent
            size: root.iconSize
            strokeWidth: 2
            visible: root.busy
            running: visible
        }

        DropArea {
            anchors.fill: parent
            onEntered: pill.draggingOver = true
            onExited: pill.draggingOver = false
            onDropped: drop => {
                pill.draggingOver = false;
                if (!root.svc)
                    return;
                root.svc.showUi();
                root.svc.scanDrop(drop);
            }
        }
    }

    horizontalBarPill: Component {
        PillContent {}
    }
    verticalBarPill: Component {
        PillContent {
            vertical: true
        }
    }

    // ------------------------------------------------------------ popout
    popoutContent: Component {
        PopoutComponent {
            id: popout

            OcrPanel {
                width: parent.width
                height: root.popoutHeight - Theme.spacingL * 2
                svc: root.svc
                focus: true
            }
        }
    }
}
