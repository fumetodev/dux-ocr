import QtQuick
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets

// The five capture sources, either as a compact row of buttons or as large tiles
// (start screen).
Item {
    id: root

    property var svc: null
    property bool tiles: false

    readonly property var sources: [
        {
            "source": "region",
            "icon": "crop_free",
            "text": I18n.trFor("duxOcr", "Region"),
            "sub": I18n.trFor("duxOcr", "Select an area"),
            "tip": I18n.trFor("duxOcr", "Select an area of the screen")
        },
        {
            "source": "window",
            "icon": "select_window",
            "text": I18n.trFor("duxOcr", "Window"),
            "sub": I18n.trFor("duxOcr", "Focused window"),
            "tip": I18n.trFor("duxOcr", "The focused window")
        },
        {
            "source": "full",
            "icon": "desktop_windows",
            "text": I18n.trFor("duxOcr", "Screen"),
            "sub": I18n.trFor("duxOcr", "Whole output"),
            "tip": I18n.trFor("duxOcr", "The whole focused output")
        },
        {
            "source": "clipboard",
            "icon": "content_paste",
            "text": I18n.trFor("duxOcr", "Clipboard"),
            "sub": "Ctrl+V",
            "tip": I18n.trFor("duxOcr", "An image or image file in the clipboard (Ctrl+V)")
        },
        {
            "source": "file",
            "icon": "image",
            "text": I18n.trFor("duxOcr", "Files"),
            "sub": "Ctrl+O",
            "tip": I18n.trFor("duxOcr", "Open one or more images (Ctrl+O)")
        }
    ]

    implicitHeight: tiles ? 84 : 40
    height: implicitHeight

    Row {
        id: row
        anchors.fill: parent
        spacing: Theme.spacingS

        Repeater {
            model: root.sources
            delegate: Item {
                id: cell
                required property var modelData
                required property int index
                readonly property bool primary: index === 0
                width: (row.width - row.spacing * 4) / 5
                height: row.height

                // compact row
                DButton {
                    visible: !root.tiles
                    anchors.fill: parent
                    maximumWidth: cell.width
                    text: cell.modelData.text
                    // drop the icon when the button is too narrow for icon + label
                    iconName: cell.width >= 150 ? cell.modelData.icon : ""
                    tooltipText: cell.modelData.tip
                    enabled: !!root.svc && !root.svc.busy
                    backgroundColor: cell.primary ? Theme.primary : Theme.surfaceContainerHighest
                    textColor: cell.primary ? Theme.onPrimary : Theme.surfaceText
                    onClicked: root.svc.startSource(cell.modelData.source)
                }

                // tile
                StyledRect {
                    visible: root.tiles
                    anchors.fill: parent
                    radius: Theme.cornerRadius
                    opacity: root.svc && root.svc.busy ? 0.5 : 1
                    color: cell.primary ? (tileMouse.containsMouse ? Qt.lighter(Theme.primaryContainer, 1.12) : Theme.primaryContainer) : (tileMouse.containsMouse ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh)

                    Column {
                        anchors.centerIn: parent
                        width: parent.width - Theme.spacingS * 2
                        spacing: 2

                        DIcon {
                            anchors.horizontalCenter: parent.horizontalCenter
                            name: cell.modelData.icon
                            size: 24
                            color: cell.primary ? Theme.onPrimaryContainer : Theme.surfaceText
                        }
                        StyledText {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideRight
                            wrapMode: Text.NoWrap
                            text: cell.modelData.text
                            font.pixelSize: Theme.fontSizeMedium
                            color: cell.primary ? Theme.onPrimaryContainer : Theme.surfaceText
                        }
                        StyledText {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideRight
                            wrapMode: Text.NoWrap
                            text: cell.modelData.sub
                            font.pixelSize: Theme.fontSizeSmall - 1
                            color: cell.primary ? Theme.withAlpha(Theme.onPrimaryContainer, 0.75) : Theme.surfaceVariantText
                        }
                    }

                    MouseArea {
                        id: tileMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: !!root.svc && !root.svc.busy
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.svc.startSource(cell.modelData.source)
                    }
                }
            }
        }
    }
}
