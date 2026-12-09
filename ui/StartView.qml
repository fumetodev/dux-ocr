import QtQuick
import QtQuick.Shapes
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets

// Before the first scan: a drop zone with the capture sources as tiles, the most
// recent scans, and the options the next scan will use.
Item {
    id: root

    property var svc: null
    property var transientSurfaceTracker: null
    signal showHistory

    readonly property var recent: svc ? svc.historyEntries.slice(0, 3) : []
    property bool draggingOver: false

    function when(t) {
        if (!t)
            return "";
        const d = new Date(t * 1000);
        const now = new Date();
        const mins = Math.round((now - d) / 60000);
        if (mins < 1)
            return I18n.trFor("duxOcr", "just now");
        if (mins < 60)
            return I18n.trFor("duxOcr", "%1 min ago").arg(mins);
        return d.toDateString() === now.toDateString() ? Qt.formatTime(d, "hh:mm") : Qt.formatDateTime(d, "dd MMM hh:mm");
    }

    // ------------------------------------------------------- drop zone
    Item {
        id: zone
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: recentBlock.visible ? recentBlock.top : footer.top
        anchors.bottomMargin: Theme.spacingM

        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: root.draggingOver ? Theme.primary : Theme.outlineVariant
                strokeWidth: 2
                strokeStyle: ShapePath.DashLine
                dashPattern: [4, 3]
                fillColor: root.draggingOver ? Theme.withAlpha(Theme.primary, 0.06) : "transparent"
                PathRectangle {
                    x: 1
                    y: 1
                    width: zone.width - 2
                    height: zone.height - 2
                    radius: Theme.cornerRadius * 1.5
                }
            }
        }

        Column {
            anchors.centerIn: parent
            width: parent.width - Theme.spacingXL * 2
            spacing: Theme.spacingXS

            DuxIcon {
                anchors.horizontalCenter: parent.horizontalCenter
                size: 56
                color: Theme.primary
            }
            Item {
                width: 1
                height: Theme.spacingXS
            }
            StyledText {
                anchors.horizontalCenter: parent.horizontalCenter
                text: I18n.trFor("duxOcr", "Drop an image here")
                font.pixelSize: Theme.fontSizeLarge
                font.weight: Font.Medium
                color: Theme.surfaceText
            }
            StyledText {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: I18n.trFor("duxOcr", "or press Ctrl+V to read the clipboard, or pick a source")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
            }
            Item {
                width: 1
                height: Theme.spacingM
            }
            SourceButtons {
                width: parent.width
                tiles: true
                svc: root.svc
            }
            Item {
                width: 1
                height: Theme.spacingS
                visible: !!root.svc && !!root.svc.lastError
            }
            StyledText {
                width: parent.width
                visible: !!root.svc && !!root.svc.lastError
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: root.svc ? root.svc.lastError : ""
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.error
            }
        }

        DropArea {
            anchors.fill: parent
            onEntered: root.draggingOver = true
            onExited: root.draggingOver = false
            onDropped: drop => {
                root.draggingOver = false;
                root.svc.scanDrop(drop);
            }
        }
    }

    // ---------------------------------------------------- recent scans
    Column {
        id: recentBlock
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: footer.top
        anchors.bottomMargin: Theme.spacingM
        spacing: Theme.spacingS
        visible: root.recent.length > 0

        Item {
            width: parent.width
            height: 22
            StyledText {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: I18n.trFor("duxOcr", "Recent scans")
                font.pixelSize: Theme.fontSizeMedium
                font.weight: Font.Medium
                color: Theme.surfaceText
            }
            StyledText {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: I18n.trFor("duxOcr", "Show all")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.primary
                MouseArea {
                    id: allMouse
                    anchors.fill: parent
                    anchors.margins: -6
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.showHistory()
                }
            }
        }

        Repeater {
            model: root.recent
            delegate: StyledRect {
                id: entry
                required property var modelData
                width: recentBlock.width
                height: 52
                radius: Theme.cornerRadius
                color: entryMouse.containsMouse ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh

                StyledRect {
                    id: thumb
                    anchors.left: parent.left
                    anchors.leftMargin: Theme.spacingXS + 2
                    anchors.verticalCenter: parent.verticalCenter
                    width: 64
                    height: 40
                    radius: Theme.cornerRadiusS
                    color: Theme.surfaceContainerLowest
                    clip: true
                    Image {
                        anchors.fill: parent
                        fillMode: Image.PreserveAspectCrop
                        verticalAlignment: Image.AlignTop
                        asynchronous: true
                        sourceSize.width: 160
                        source: entry.modelData.image ? "file://" + entry.modelData.image.split("/").map(encodeURIComponent).join("/") : ""
                    }
                    DIcon {
                        anchors.centerIn: parent
                        visible: !entry.modelData.image
                        name: "notes"
                        size: 18
                        color: Theme.outline
                    }
                }
                StyledText {
                    anchors.left: thumb.right
                    anchors.leftMargin: Theme.spacingM
                    anchors.right: time.left
                    anchors.rightMargin: Theme.spacingM
                    anchors.verticalCenter: parent.verticalCenter
                    text: (entry.modelData.preview || "").replace(/\n+/g, "  ⏎  ")
                    elide: Text.ElideRight
                    wrapMode: Text.NoWrap
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.surfaceText
                }
                StyledText {
                    id: time
                    anchors.right: parent.right
                    anchors.rightMargin: Theme.spacingM
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.when(entry.modelData.time)
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                }
                MouseArea {
                    id: entryMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.svc.openHistory(entry.modelData.id)
                }
            }
        }
    }

    // ---------------------------------------------------------- footer
    Item {
        id: footer
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 40

        Row {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacingS
            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                text: I18n.trFor("duxOcr", "Next scan:")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
            }
            OptionDropdowns {
                anchors.verticalCenter: parent.verticalCenter
                svc: root.svc
                reprocessOnChange: false
                transientSurfaceTracker: root.transientSurfaceTracker
            }
        }
        DActionButton {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            iconName: "settings"
            tooltipText: I18n.trFor("duxOcr", "Plugin settings")
            onClicked: root.svc.openSettings()
        }
    }
}
