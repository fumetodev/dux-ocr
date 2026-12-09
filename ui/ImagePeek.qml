import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets

// The scanned image, fitted to the panel width, with the detected text boxes on top.
// Collapsed it shows a strip of `collapsedHeight` px that scrolls (wheel/drag, or
// automatically to the selected line); "Show whole image" grows it up to `maxHeight`.
StyledRect {
    id: root

    property var svc: null
    property real collapsedHeight: 220
    property real maxHeight: 600

    readonly property var result: svc ? svc.result : null
    readonly property var items: result && result.items ? result.items : []
    readonly property string imagePath: result && result.image ? result.image : ""
    readonly property bool imageReady: img.status === Image.Ready && img.implicitWidth > 0
    readonly property real naturalHeight: imageReady ? width * img.implicitHeight / img.implicitWidth : collapsedHeight
    readonly property bool expanded: !!svc && svc.imageExpanded
    readonly property bool canExpand: imageReady && naturalHeight > collapsedHeight + 4
    readonly property bool showBoxes: !!svc && svc.showBoxes
    property int hoveredIndex: -1

    height: Math.round(expanded ? Math.min(naturalHeight, Math.max(collapsedHeight, maxHeight)) : Math.min(naturalHeight, collapsedHeight))
    Behavior on height {
        NumberAnimation {
            duration: Theme.shortDuration
            easing.type: Easing.OutCubic
        }
    }

    radius: Theme.cornerRadius
    color: Theme.surfaceContainerHigh
    border.color: svc && svc.busy ? Theme.primary : "transparent"
    border.width: 1
    clip: true

    function boxBounds(it) {
        const p = it.box;
        return {
            "minX": Math.min(p[0][0], p[1][0], p[2][0], p[3][0]),
            "maxX": Math.max(p[0][0], p[1][0], p[2][0], p[3][0]),
            "minY": Math.min(p[0][1], p[1][1], p[2][1], p[3][1]),
            "maxY": Math.max(p[0][1], p[1][1], p[2][1], p[3][1])
        };
    }

    // Bring the selected line into view (centred) when the strip is too short to show everything.
    function scrollToSelected() {
        if (!svc || svc.selectedLine < 0 || svc.selectedLine >= items.length || !imageReady || !result || !result.height)
            return;
        const b = boxBounds(items[svc.selectedLine]);
        const sy = img.height / result.height;
        const centre = (b.minY + b.maxY) / 2 * sy;
        const maxY = Math.max(0, flick.contentHeight - flick.height);
        flick.contentY = Math.max(0, Math.min(maxY, centre - flick.height / 2));
    }

    Connections {
        target: root.svc
        function onSelectedLineChanged() {
            root.scrollToSelected();
        }
        function onRevisionChanged() {
            flick.contentY = 0;
        }
    }
    onHeightChanged: scrollTimer.restart()
    onImageReadyChanged: scrollTimer.restart()
    Timer {
        id: scrollTimer
        interval: Theme.shortDuration + 20
        onTriggered: root.scrollToSelected()
    }

    DFlickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: Math.max(height, root.naturalHeight)
        interactive: contentHeight > height + 1
        clip: true
        Behavior on contentY {
            enabled: !flick.moving
            NumberAnimation {
                duration: 240
                easing.type: Easing.OutCubic
            }
        }

        Image {
            id: img
            width: flick.width
            height: root.naturalHeight
            visible: root.imageReady
            fillMode: Image.Stretch
            asynchronous: true
            cache: false
            smooth: true
            mipmap: true
            sourceSize.width: 2000
            source: root.imagePath ? "file://" + root.imagePath.split("/").map(encodeURIComponent).join("/") + "?r=" + (root.svc ? root.svc.revision : 0) : ""
            opacity: root.svc && root.svc.busy ? 0.3 : 1
            Behavior on opacity {
                NumberAnimation {
                    duration: Theme.shortDuration
                }
            }

            Item {
                id: overlay
                anchors.fill: parent
                visible: root.showBoxes && root.imageReady && !!root.result && root.result.width > 0
                readonly property real sx: root.result && root.result.width ? width / root.result.width : 1
                readonly property real sy: root.result && root.result.height ? height / root.result.height : 1

                Repeater {
                    model: root.items
                    delegate: Rectangle {
                        id: box
                        required property var modelData
                        required property int index
                        readonly property var b: root.boxBounds(modelData)
                        readonly property bool low: modelData.score < 0.8
                        readonly property bool selected: !!root.svc && root.svc.textView === "lines" && root.svc.selectedLines.indexOf(index) >= 0
                        readonly property color tint: low ? Theme.error : Theme.primary
                        x: b.minX * overlay.sx - 2
                        y: b.minY * overlay.sy - 2
                        width: (b.maxX - b.minX) * overlay.sx + 4
                        height: (b.maxY - b.minY) * overlay.sy + 4
                        radius: 3
                        color: Theme.withAlpha(tint, selected ? 0.28 : (boxMouse.containsMouse ? 0.2 : 0.07))
                        border.width: selected ? 2 : 1
                        border.color: Theme.withAlpha(tint, selected ? 1 : 0.7)

                        MouseArea {
                            id: boxMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onContainsMouseChanged: root.hoveredIndex = containsMouse ? box.index : (root.hoveredIndex === box.index ? -1 : root.hoveredIndex)
                            onClicked: mouse => root.svc.selectLine(box.index, true, mouse.modifiers)
                            onDoubleClicked: root.svc.copyText(box.modelData.text, false)
                        }
                    }
                }
            }
        }
    }

    // fade at the bottom while there is more image below the strip
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 56
        visible: root.imageReady && flick.contentY + flick.height < flick.contentHeight - 1
        gradient: Gradient {
            GradientStop {
                position: 0
                color: Theme.withAlpha(Theme.surfaceContainerHigh, 0)
            }
            GradientStop {
                position: 1
                color: Theme.withAlpha(Theme.surfaceContainerHigh, 0.92)
            }
        }
    }

    // hovered box: text + confidence
    StyledRect {
        visible: root.hoveredIndex >= 0 && root.hoveredIndex < root.items.length
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: Theme.spacingS
        width: Math.min(hoverText.implicitWidth + Theme.spacingM * 2, parent.width - tools.width - Theme.spacingS * 3)
        height: hoverText.implicitHeight + Theme.spacingXS * 2
        radius: height / 2
        color: Theme.withAlpha(Theme.surfaceContainerHighest, 0.96)

        StyledText {
            id: hoverText
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: Theme.spacingM
            anchors.rightMargin: Theme.spacingM
            readonly property var it: root.hoveredIndex >= 0 && root.hoveredIndex < root.items.length ? root.items[root.hoveredIndex] : null
            text: it ? it.text + "  ·  " + Math.round(it.score * 100) + "%" : ""
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceText
            elide: Text.ElideRight
            wrapMode: Text.NoWrap
        }
    }

    // top-right tools
    Row {
        id: tools
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: Theme.spacingS
        spacing: Theme.spacingXS
        visible: root.imageReady && !(root.svc && root.svc.busy)

        DActionButton {
            iconName: root.showBoxes ? "select_all" : "deselect"
            backgroundColor: Theme.withAlpha(Theme.surfaceContainerHighest, 0.92)
            iconColor: root.showBoxes ? Theme.primary : Theme.surfaceText
            tooltipText: root.showBoxes ? I18n.trFor("duxOcr", "Hide text boxes") : I18n.trFor("duxOcr", "Show text boxes")
            onClicked: root.svc.setShowBoxes(!root.showBoxes)
        }
        DActionButton {
            iconName: "open_in_new"
            backgroundColor: Theme.withAlpha(Theme.surfaceContainerHighest, 0.92)
            iconColor: Theme.surfaceText
            tooltipText: I18n.trFor("duxOcr", "Open the image")
            onClicked: Quickshell.execDetached(["xdg-open", root.imagePath])
        }
    }

    // expand / collapse
    StyledRect {
        id: expander
        visible: root.canExpand && !(root.svc && root.svc.busy)
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.spacingS
        width: expRow.implicitWidth + Theme.spacingM * 2
        height: 30
        radius: 15
        color: expMouse.containsMouse ? Theme.surfaceContainerHighest : Theme.withAlpha(Theme.surfaceContainerHighest, 0.94)

        Row {
            id: expRow
            anchors.centerIn: parent
            spacing: Theme.spacingXS
            DIcon {
                anchors.verticalCenter: parent.verticalCenter
                name: root.expanded ? "expand_less" : "expand_more"
                size: 18
                color: Theme.primary
            }
            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                text: root.expanded ? I18n.trFor("duxOcr", "Collapse image") : I18n.trFor("duxOcr", "Show whole image")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceText
            }
        }
        MouseArea {
            id: expMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.svc.imageExpanded = !root.svc.imageExpanded
        }
    }

    // busy
    Column {
        anchors.centerIn: parent
        spacing: Theme.spacingS
        visible: !!(root.svc && root.svc.busy)

        DLoadingIndicator {
            anchors.horizontalCenter: parent.horizontalCenter
            size: 48
            contained: true
        }
        StyledText {
            anchors.horizontalCenter: parent.horizontalCenter
            text: {
                if (!root.svc)
                    return "";
                if (root.svc.batchTotal > 1)
                    return I18n.trFor("duxOcr", "Reading image %1 of %2…").arg(root.svc.batchDone + 1).arg(root.svc.batchTotal);
                return root.svc.phase === "capture" ? I18n.trFor("duxOcr", "Waiting for the capture…") : I18n.trFor("duxOcr", "Reading text…");
            }
            color: Theme.surfaceText
            font.pixelSize: Theme.fontSizeMedium
        }
        DButton {
            anchors.horizontalCenter: parent.horizontalCenter
            text: I18n.trFor("duxOcr", "Cancel")
            iconName: "close"
            buttonHeight: 32
            backgroundColor: Theme.surfaceContainerHighest
            textColor: Theme.surfaceText
            onClicked: root.svc.cancelScan()
        }
    }

    // error
    Column {
        anchors.centerIn: parent
        width: parent.width - Theme.spacingXL * 2
        spacing: Theme.spacingS
        visible: !!(root.svc && root.svc.lastError) && !root.svc.busy

        DIcon {
            anchors.horizontalCenter: parent.horizontalCenter
            name: "error"
            size: 28
            color: Theme.error
        }
        StyledText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            maximumLineCount: 4
            elide: Text.ElideRight
            text: root.svc ? root.svc.lastError : ""
            color: Theme.error
            font.pixelSize: Theme.fontSizeSmall
        }
    }

    DropArea {
        anchors.fill: parent
        onDropped: drop => root.svc.scanDrop(drop)
    }
}
