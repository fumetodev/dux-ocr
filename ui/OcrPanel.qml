import QtQuick
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets

// The whole Dux OCR interface. Used by the bar popout and by the centred overlay;
// all state lives in the service (`svc`), so either can close and reopen without
// losing the scan, edits, view or selection.
FocusScope {
    id: root

    property var svc: null
    property bool inOverlay: false
    property var transientSurfaceTracker: null
    signal closeRequested

    readonly property bool ready: !!svc && svc.installed
    readonly property bool startState: ready && !svc.result && !svc.busy && svc.resultText === ""
    readonly property int tab: svc ? svc.currentTab : 0

    focus: true

    readonly property string statusLine: {
        const s = root.svc;
        if (!s)
            return I18n.trFor("duxOcr", "Starting…");
        if (!s.statusKnown)
            return I18n.trFor("duxOcr", "Checking the OCR engine…");
        if (!s.installed)
            return I18n.trFor("duxOcr", "The OCR engine is not installed yet");
        if (s.busy)
            return s.phase === "capture" ? I18n.trFor("duxOcr", "Waiting for the capture…") : I18n.trFor("duxOcr", "Reading text…");
        const r = s.result;
        if (r && r.timings) {
            const lines = r.line_count === 1 ? I18n.trFor("duxOcr", "1 line") : I18n.trFor("duxOcr", "%1 lines").arg(r.line_count || 0);
            return lines + "  ·  " + I18n.trFor("duxOcr", "%1% confidence").arg(Math.round((r.mean_score || 0) * 100)) + (r.timings.total_ms ? "  ·  " + Math.round(r.timings.total_ms) + " ms" : "");
        }
        if (r)
            return I18n.trFor("duxOcr", "From history");
        return s.backendStatus && s.backendStatus.server && s.backendStatus.server.running ? I18n.trFor("duxOcr", "Ready · model in memory") : I18n.trFor("duxOcr", "Ready · runs on this computer");
    }

    Keys.onPressed: event => {
        const ctrl = event.modifiers & Qt.ControlModifier;
        const hasLineSelection = !!root.svc && root.svc.textView === "lines" && root.svc.selectedLines.length > 0;
        if (event.key === Qt.Key_Escape && root.inOverlay && !hasLineSelection) {
            root.closeRequested();
            event.accepted = true;
            return;
        }
        if (!root.ready)
            return;
        const editing = scanView.visible && scanView.textArea.activeFocus;
        if (ctrl && event.key === Qt.Key_V && !editing) {
            root.svc.scan("clipboard", {
                "reopen": true
            });
            event.accepted = true;
        } else if (ctrl && event.key === Qt.Key_O) {
            root.svc.openFileDialog();
            event.accepted = true;
        } else if (ctrl && event.key === Qt.Key_C && !editing && root.svc.resultText) {
            const lines = root.svc.textView === "lines" && root.svc.selectedLines.length > 0;
            root.svc.copyText(lines ? root.svc.selectedLinesText() : root.svc.resultText, false);
            event.accepted = true;
        } else if (root.svc.textView === "lines" && root.svc.result && root.svc.result.items) {
            const n = root.svc.result.items.length;
            if (ctrl && event.key === Qt.Key_A) {
                root.svc.selectAllLines();
                event.accepted = true;
            } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Up) {
                // ↑/↓ move, Shift+↑/↓ extend the selection
                const cur = root.svc.selectedLine;
                const next = Math.max(0, Math.min(n - 1, cur < 0 ? 0 : cur + (event.key === Qt.Key_Down ? 1 : -1)));
                root.svc.selectLine(next, false, event.modifiers & Qt.ShiftModifier);
                event.accepted = true;
            } else if (event.key === Qt.Key_Escape && hasLineSelection) {
                // Escape clears the selection first; a second Escape closes
                root.svc.clearLineSelection();
                event.accepted = true;
            }
        }
    }

    // ------------------------------------------------------------ header
    Item {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: 44

        Row {
            anchors.left: parent.left
            anchors.right: headerRight.left
            anchors.rightMargin: Theme.spacingM
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacingM

            DuxIcon {
                anchors.verticalCenter: parent.verticalCenter
                size: 26
                color: Theme.primary
            }
            StyledText {
                id: titleText
                anchors.verticalCenter: parent.verticalCenter
                text: I18n.trFor("duxOcr", "Dux OCR")
                font.pixelSize: Theme.fontSizeLarge + 4
                color: Theme.surfaceText
            }
            StyledText {
                anchors.baseline: titleText.baseline
                width: Math.max(0, parent.width - titleText.implicitWidth - 26 - parent.spacing * 2)
                readonly property bool flashing: !!root.svc && root.svc.flashText !== ""
                text: flashing ? root.svc.flashText : root.statusLine
                font.pixelSize: Theme.fontSizeMedium
                font.weight: flashing ? Font.Medium : Font.Normal
                color: flashing ? (root.svc.flashIsError ? Theme.error : Theme.primary) : Theme.surfaceVariantText
                elide: Text.ElideRight
                wrapMode: Text.NoWrap
            }
        }

        Row {
            id: headerRight
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacingS

            DButtonGroup {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.ready
                size: "small"
                checkEnabled: false
                model: [
                    {
                        "text": I18n.trFor("duxOcr", "Scan"),
                        "icon": "document_scanner"
                    },
                    {
                        "text": I18n.trFor("duxOcr", "History"),
                        "icon": "history"
                    }
                ]
                currentIndex: root.tab
                onSelectionChanged: (index, selected) => {
                    if (selected && root.svc) {
                        root.svc.currentTab = index;
                        if (index === 1)
                            root.svc.refreshHistory();
                    }
                }
            }
            DActionButton {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.inOverlay
                iconName: "close"
                tooltipText: I18n.trFor("duxOcr", "Close (Esc)")
                onClicked: root.closeRequested()
            }
        }
    }

    // -------------------------------------------------------------- body
    Item {
        id: body
        anchors.top: header.bottom
        anchors.topMargin: Theme.spacingS
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom

        DFlickable {
            anchors.fill: parent
            visible: !!root.svc && root.svc.statusKnown && !root.svc.installed
            contentHeight: setup.implicitHeight
            clip: true
            SetupPanel {
                id: setup
                width: parent.width
                svc: root.svc
            }
        }

        DLoadingIndicator {
            anchors.centerIn: parent
            visible: !root.svc || !root.svc.statusKnown
            size: 48
            contained: true
        }

        HistoryList {
            anchors.fill: parent
            visible: root.ready && root.tab === 1
            svc: root.svc
            onOpened: root.svc.currentTab = 0
        }

        StartView {
            anchors.fill: parent
            transientSurfaceTracker: root.transientSurfaceTracker
            visible: root.ready && root.tab === 0 && root.startState
            svc: root.svc
            onShowHistory: {
                root.svc.refreshHistory();
                root.svc.currentTab = 1;
            }
        }

        ScanView {
            id: scanView
            anchors.fill: parent
            transientSurfaceTracker: root.transientSurfaceTracker
            visible: root.ready && root.tab === 0 && !root.startState
            svc: root.svc
        }
    }
}
