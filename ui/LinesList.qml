import QtQuick
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets

// Every detected line as its own row. Click a row to find it in the image,
// double-click (or the copy button) to copy just that line.
DListView {
    id: root

    property var svc: null
    readonly property var items: svc && svc.result && svc.result.items ? svc.result.items : []

    clip: true
    spacing: 3
    model: items
    boundsBehavior: Flickable.StopAtBounds

    Connections {
        target: root.svc
        function onSelectedLineChanged() {
            Qt.callLater(root.showSelected);
        }
    }
    function showSelected() {
        if (root.svc && root.svc.selectedLine >= 0 && root.svc.selectedLine < root.count) {
            root.forceLayout();
            root.positionViewAtIndex(root.svc.selectedLine, ListView.Contain);
        }
    }
    onVisibleChanged: if (visible)
        Qt.callLater(showSelected)

    delegate: Rectangle {
        id: row
        required property var modelData
        required property int index
        readonly property bool selected: !!root.svc && root.svc.selectedLines.indexOf(index) >= 0
        readonly property bool low: modelData.score < 0.8

        width: root.width
        height: Math.max(34, lineText.implicitHeight + Theme.spacingS * 2)
        radius: Theme.cornerRadiusS
        color: selected ? Theme.primaryContainer : (low ? Theme.withAlpha(Theme.error, 0.12) : (rowMouse.containsMouse ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh))
        border.width: selected || low ? 1 : 0
        border.color: selected ? Theme.primary : Theme.withAlpha(Theme.error, 0.55)

        MouseArea {
            id: rowMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: mouse => root.svc.selectLine(row.index, false, mouse.modifiers)
            onDoubleClicked: root.svc.copyText(row.modelData.text, false)
        }

        StyledText {
            id: num
            anchors.left: parent.left
            anchors.leftMargin: Theme.spacingS
            anchors.verticalCenter: parent.verticalCenter
            width: 22
            horizontalAlignment: Text.AlignRight
            text: String(row.index + 1)
            font.pixelSize: Theme.fontSizeSmall - 1
            color: Theme.outline
        }

        StyledText {
            id: lineText
            anchors.left: num.right
            anchors.leftMargin: Theme.spacingM
            anchors.right: badge.visible ? badge.left : copyBtn.left
            anchors.rightMargin: Theme.spacingS
            anchors.verticalCenter: parent.verticalCenter
            text: row.modelData.text
            wrapMode: Text.Wrap
            font.pixelSize: Theme.fontSizeMedium
            font.family: root.svc && root.svc.useMonoFont ? Theme.monoFontFamily : Theme.fontFamily
            color: row.selected ? Theme.onPrimaryContainer : Theme.surfaceText
        }

        StyledRect {
            id: badge
            visible: row.low
            anchors.right: copyBtn.left
            anchors.rightMargin: Theme.spacingXS
            anchors.verticalCenter: parent.verticalCenter
            width: badgeText.implicitWidth + Theme.spacingS * 2
            height: 20
            radius: 10
            color: Theme.errorContainer
            StyledText {
                id: badgeText
                anchors.centerIn: parent
                text: Math.round(row.modelData.score * 100) + "%"
                font.pixelSize: Theme.fontSizeSmall - 1
                font.weight: Font.Medium
                color: Theme.onErrorContainer
            }
        }

        DActionButton {
            id: copyBtn
            anchors.right: parent.right
            anchors.rightMargin: Theme.spacingXS
            anchors.verticalCenter: parent.verticalCenter
            opacity: row.selected || rowMouse.containsMouse ? 1 : 0
            iconName: "content_copy"
            iconSize: 16
            iconColor: row.selected ? Theme.primary : Theme.surfaceVariantText
            tooltipText: I18n.trFor("duxOcr", "Copy this line")
            onClicked: root.svc.copyText(row.modelData.text, false)
        }
    }

    StyledText {
        anchors.centerIn: parent
        visible: root.count === 0
        text: root.svc && root.svc.busy ? "" : I18n.trFor("duxOcr", "No lines")
        color: Theme.outline
    }
}
