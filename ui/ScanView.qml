import QtQuick
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets

// Result layout: capture sources, the image on top (collapsed strip by default),
// the text underneath (editable text, or one row per detected line), actions.
Item {
    id: root

    property var svc: null
    readonly property bool linesView: !!svc && svc.textView === "lines"
    readonly property var result: svc ? svc.result : null
    readonly property int selectedCount: svc ? svc.selectedLines.length : 0
    property alias textArea: textArea
    property var transientSurfaceTracker: null

    // ---------------------------------------------------------- sources
    SourceButtons {
        id: sources
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        svc: root.svc
    }

    // ------------------------------------------------------------ image
    ImagePeek {
        id: peek
        anchors.top: sources.bottom
        anchors.topMargin: Theme.spacingM
        anchors.left: parent.left
        anchors.right: parent.right
        svc: root.svc
        collapsedHeight: Math.min(root.svc ? root.svc.collapsedHeight : 220, root.height * 0.45)
        // when expanded, leave at least ~150 px for the text below
        maxHeight: root.height - sources.height - footer.height - Theme.spacingM * 3 - 150
    }

    // ------------------------------------------------------------- text
    StyledRect {
        id: textPanel
        anchors.top: peek.bottom
        anchors.topMargin: Theme.spacingM
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: footer.top
        anchors.bottomMargin: Theme.spacingM
        radius: Theme.cornerRadius
        color: Theme.surfaceContainer
        border.width: 1
        border.color: textArea.activeFocus ? Theme.primary : Theme.outlineVariant

        Item {
            id: textHeader
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: Theme.spacingS
            anchors.leftMargin: Theme.spacingM
            height: 32

            StyledText {
                anchors.left: parent.left
                anchors.right: viewSwitch.left
                anchors.rightMargin: Theme.spacingS
                anchors.verticalCenter: parent.verticalCenter
                elide: Text.ElideRight
                wrapMode: Text.NoWrap
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
                text: {
                    if (!root.svc)
                        return "";
                    const dropped = root.result && root.result.dropped > 0 ? "  ·  " + I18n.trFor("duxOcr", "%1 low-confidence boxes hidden").arg(root.result.dropped) : "";
                    if (root.linesView)
                        return (root.selectedCount > 1 ? I18n.trFor("duxOcr", "%1 lines selected · Esc clears").arg(root.selectedCount) : I18n.trFor("duxOcr", "Click a line to find it · Shift/Ctrl+click for more")) + dropped;
                    return I18n.trFor("duxOcr", "Recognised text · editable") + "  ·  " + I18n.trFor("duxOcr", "%1 characters").arg(root.svc.resultText.length) + dropped;
                }
            }

            DButtonGroup {
                id: viewSwitch
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                size: "small"
                checkEnabled: false
                model: [
                    {
                        "text": I18n.trFor("duxOcr", "Text"),
                        "icon": "notes"
                    },
                    {
                        "text": I18n.trFor("duxOcr", "Lines"),
                        "icon": "format_list_numbered"
                    }
                ]
                currentIndex: root.linesView ? 1 : 0
                onSelectionChanged: (index, selected) => {
                    if (selected && root.svc)
                        root.svc.setTextView(index === 1 ? "lines" : "text");
                }
            }
        }

        // editable text
        DFlickable {
            id: textFlick
            visible: !root.linesView
            anchors.top: textHeader.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: Theme.spacingM
            anchors.topMargin: Theme.spacingXS
            contentWidth: width
            contentHeight: textArea.implicitHeight
            clip: true

            TextEdit {
                id: textArea
                width: textFlick.width
                text: root.svc ? root.svc.resultText : ""
                wrapMode: root.svc && !root.svc.setting("wrapText", true) ? TextEdit.NoWrap : TextEdit.Wrap
                font.pixelSize: Theme.fontSizeMedium
                font.family: root.svc && root.svc.useMonoFont ? Theme.monoFontFamily : Theme.fontFamily
                color: Theme.surfaceText
                selectionColor: Theme.withAlpha(Theme.primary, 0.35)
                selectedTextColor: Theme.surfaceText
                selectByMouse: true
                persistentSelection: true
                onTextChanged: {
                    if (root.svc && root.svc.resultText !== text)
                        root.svc.resultText = text;
                }
                onCursorRectangleChanged: {
                    if (cursorRectangle.y < textFlick.contentY)
                        textFlick.contentY = cursorRectangle.y;
                    else if (cursorRectangle.y + cursorRectangle.height > textFlick.contentY + textFlick.height)
                        textFlick.contentY = cursorRectangle.y + cursorRectangle.height - textFlick.height;
                }

                StyledText {
                    text: root.svc && root.svc.busy ? "" : I18n.trFor("duxOcr", "No text was found in this image.")
                    color: Theme.outline
                    visible: textArea.text === "" && !textArea.activeFocus
                    width: parent.width
                    wrapMode: Text.WordWrap
                    font.pixelSize: Theme.fontSizeMedium
                }
            }
        }

        // one row per detected line
        LinesList {
            visible: root.linesView
            anchors.top: textHeader.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: Theme.spacingS
            anchors.topMargin: Theme.spacingXS
            svc: root.svc
        }
    }

    // ----------------------------------------------------------- footer
    Item {
        id: footer
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: copyBtn.height

        Row {
            anchors.left: parent.left
            anchors.right: actions.left
            anchors.rightMargin: Theme.spacingS
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacingXS
            clip: true

            DActionButton {
                anchors.verticalCenter: parent.verticalCenter
                iconName: "delete_sweep"
                enabled: !!root.svc && !root.svc.busy
                tooltipText: I18n.trFor("duxOcr", "Clear and start over")
                onClicked: root.svc.clearResult()
            }
            DActionButton {
                anchors.verticalCenter: parent.verticalCenter
                iconName: "refresh"
                enabled: !!root.result && !!root.result.image && !root.svc.busy
                tooltipText: I18n.trFor("duxOcr", "Read the same image again")
                onClicked: root.svc.reprocess({})
            }
            OptionDropdowns {
                anchors.verticalCenter: parent.verticalCenter
                svc: root.svc
                transientSurfaceTracker: root.transientSurfaceTracker
            }
        }

        Row {
            id: actions
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacingS

            DActionButton {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.linesView
                iconName: "deselect"
                enabled: root.selectedCount > 0
                tooltipText: I18n.trFor("duxOcr", "Clear the selection")
                onClicked: root.svc.clearLineSelection()
            }
            DActionButton {
                anchors.verticalCenter: parent.verticalCenter
                visible: !root.linesView
                iconName: "save"
                enabled: !!root.svc && root.svc.resultText !== "" && !root.svc.busy
                tooltipText: I18n.trFor("duxOcr", "Save the text to a file…")
                onClicked: root.svc.openSaveDialog()
            }
            DButton {
                id: copyBtn
                text: {
                    if (root.linesView)
                        return root.selectedCount === 0 ? I18n.trFor("duxOcr", "Copy all") : (root.selectedCount === 1 ? I18n.trFor("duxOcr", "Copy line") : I18n.trFor("duxOcr", "Copy %1 lines").arg(root.selectedCount));
                    return textArea.selectedText ? I18n.trFor("duxOcr", "Copy selection") : I18n.trFor("duxOcr", "Copy all");
                }
                iconName: "content_copy"
                enabled: !!root.svc && root.svc.resultText !== "" && !root.svc.busy
                onClicked: {
                    if (root.linesView)
                        root.svc.copyText(root.selectedCount > 0 ? root.svc.selectedLinesText() : root.svc.resultText, false);
                    else
                        root.svc.copyText(textArea.selectedText ? textArea.selectedText : root.svc.resultText, false);
                }
            }
        }
    }
}
