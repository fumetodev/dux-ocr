import QtQuick
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets

// Recent scans (persisted by the backend). Click to reopen, copy or delete.
Item {
    id: root

    property var svc: null
    signal opened

    readonly property var entries: svc ? svc.historyEntries : []

    function sourceIcon(src) {
        switch (src) {
        case "region":
        case "last":
            return "crop_free";
        case "window":
            return "select_window";
        case "full":
        case "all":
            return "desktop_windows";
        case "clipboard":
        case "primary":
            return "content_paste";
        default:
            return "image";
        }
    }

    function when(t) {
        if (!t)
            return "";
        const d = new Date(t * 1000);
        const now = new Date();
        const sameDay = d.toDateString() === now.toDateString();
        return sameDay ? Qt.formatTime(d, "hh:mm") : Qt.formatDateTime(d, "dd MMM hh:mm");
    }

    Column {
        anchors.centerIn: parent
        spacing: Theme.spacingS
        visible: root.entries.length === 0

        DIcon {
            anchors.horizontalCenter: parent.horizontalCenter
            name: "history"
            size: 40
            color: Theme.outlineVariant
        }
        StyledText {
            anchors.horizontalCenter: parent.horizontalCenter
            text: root.svc && root.svc.setting("historyEnabled", true) ? I18n.trFor("duxOcr", "No scans yet") : I18n.trFor("duxOcr", "History is turned off in the plugin settings")
            color: Theme.surfaceVariantText
        }
    }

    DListView {
        id: list
        anchors.fill: parent
        anchors.bottomMargin: footer.height + Theme.spacingS
        clip: true
        spacing: Theme.spacingXS
        model: root.entries
        visible: root.entries.length > 0

        delegate: StyledRect {
            id: row
            required property var modelData
            required property int index
            width: list.width
            height: 64
            radius: Theme.cornerRadius
            color: rowMouse.containsMouse ? Theme.surfaceContainerHigh : Theme.surfaceContainer

            MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.svc.openHistory(row.modelData.id);
                    root.opened();
                }
            }

            Row {
                anchors.fill: parent
                anchors.margins: Theme.spacingS
                spacing: Theme.spacingM

                StyledRect {
                    width: 72
                    height: parent.height
                    radius: Theme.cornerRadiusS
                    color: Theme.surfaceContainerHighest
                    clip: true

                    Image {
                        anchors.fill: parent
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        sourceSize.width: 144
                        source: row.modelData.image ? "file://" + row.modelData.image.split("/").map(encodeURIComponent).join("/") : ""
                        visible: status === Image.Ready
                    }
                    DIcon {
                        anchors.centerIn: parent
                        name: root.sourceIcon(row.modelData.source)
                        size: 20
                        color: Theme.surfaceVariantText
                        visible: !row.modelData.image
                    }
                }

                Column {
                    width: parent.width - 72 - actions.width - Theme.spacingM * 2
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2

                    StyledText {
                        width: parent.width
                        text: (row.modelData.preview || "").replace(/\n/g, " ⏎ ")
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        color: Theme.surfaceText
                        font.pixelSize: Theme.fontSizeMedium
                    }
                    Row {
                        spacing: Theme.spacingXS
                        DIcon {
                            name: root.sourceIcon(row.modelData.source)
                            size: 14
                            color: Theme.surfaceVariantText
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        StyledText {
                            text: root.when(row.modelData.time) + "  ·  " + (row.modelData.lines === 1 ? I18n.trFor("duxOcr", "1 line") : I18n.trFor("duxOcr", "%1 lines").arg(row.modelData.lines)) + "  ·  " + I18n.trFor("duxOcr", "%1 chars").arg(row.modelData.chars)
                            color: Theme.surfaceVariantText
                            font.pixelSize: Theme.fontSizeSmall
                        }
                    }
                }

                Row {
                    id: actions
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.spacingXS
                    opacity: rowMouse.containsMouse || copyBtn.hovered || delBtn.hovered ? 1 : 0.55

                    DActionButton {
                        id: copyBtn
                        iconName: "content_copy"
                        tooltipText: I18n.trFor("duxOcr", "Copy text")
                        onClicked: {
                            Proc.runCommand("duxOcr.histCopy", root.svc.backendCmd(["history", "get", row.modelData.id]), (out, code) => {
                                try {
                                    const e = JSON.parse(out.trim());
                                    if (e.ok)
                                        root.svc.copyText(e.text, false);
                                } catch (err) {}
                            }, 0, 15000);
                        }
                    }
                    DActionButton {
                        id: delBtn
                        iconName: "delete"
                        iconColor: Theme.error
                        tooltipText: I18n.trFor("duxOcr", "Delete")
                        onClicked: root.svc.deleteHistory(row.modelData.id)
                    }
                }
            }
        }
    }

    Row {
        id: footer
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        spacing: Theme.spacingS
        visible: root.entries.length > 0

        StyledText {
            anchors.verticalCenter: parent.verticalCenter
            text: I18n.trFor("duxOcr", "%1 saved scans").arg(root.entries.length)
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
        }
        DButton {
            text: I18n.trFor("duxOcr", "Clear history")
            iconName: "delete_sweep"
            backgroundColor: Theme.errorContainer
            textColor: Theme.error
            onClicked: root.svc.clearHistory()
        }
    }
}
