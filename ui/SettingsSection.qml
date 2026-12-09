import QtQuick
import qs.Common
import qs.Widgets
import qs.DCommon.Widgets

// A titled card for the settings page. Forwards loadValue() to nested
// *Setting components so they reload when the plugin service is injected.
StyledRect {
    id: root

    property string title: ""
    property string icon: ""
    property string subtitle: ""
    default property alias content: inner.data

    width: parent ? parent.width : 400
    height: col.implicitHeight + Theme.spacingL * 2
    radius: Theme.cornerRadius
    color: Theme.surfaceContainer

    function loadValue() {
        for (let i = 0; i < inner.children.length; i++) {
            const c = inner.children[i];
            if (c.loadValue)
                c.loadValue();
        }
    }

    Column {
        id: col
        width: parent.width - Theme.spacingL * 2
        anchors.centerIn: parent
        spacing: Theme.spacingM

        Row {
            width: parent.width
            spacing: Theme.spacingS
            visible: root.title !== ""

            DIcon {
                name: root.icon
                size: 20
                color: Theme.primary
                visible: root.icon !== ""
                anchors.verticalCenter: parent.verticalCenter
            }
            Column {
                width: parent.width - 28
                anchors.verticalCenter: parent.verticalCenter
                StyledText {
                    text: root.title
                    font.pixelSize: Theme.fontSizeLarge
                    font.weight: Font.Medium
                    color: Theme.surfaceText
                }
                StyledText {
                    width: parent.width
                    visible: root.subtitle !== ""
                    text: root.subtitle
                    wrapMode: Text.WordWrap
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                }
            }
        }

        Column {
            id: inner
            width: parent.width
            spacing: Theme.spacingM
        }
    }
}
