import QtQuick
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets

// First-run / repair UI: runs install.sh and shows its progress.
Column {
    id: root

    property var svc: null
    property bool compact: false

    spacing: Theme.spacingM

    Row {
        width: parent.width
        spacing: Theme.spacingM

        DIcon {
            name: root.svc && root.svc.installing ? "downloading" : "deployed_code"
            size: 36
            color: Theme.primary
            anchors.verticalCenter: parent.verticalCenter
        }
        Column {
            width: parent.width - 36 - Theme.spacingM
            spacing: 2
            anchors.verticalCenter: parent.verticalCenter

            StyledText {
                text: I18n.trFor("duxOcr", "Set up the OCR engine")
                font.pixelSize: Theme.fontSizeLarge
                font.weight: Font.Medium
                color: Theme.surfaceText
            }
            StyledText {
                width: parent.width
                wrapMode: Text.WordWrap
                text: I18n.trFor("duxOcr", "Dux OCR runs PaddleOCR PP-OCRv6 (small) locally on your CPU. The installer creates a private Python environment with ONNX Runtime (~120 MB) and converts the PP-OCRv6 safetensors weights from Hugging Face to ONNX (a temporary PyTorch download of ~1 GB is used once and removed). Nothing leaves your computer when scanning.")
                color: Theme.surfaceVariantText
                font.pixelSize: Theme.fontSizeSmall
            }
        }
    }

    // progress
    Column {
        width: parent.width
        spacing: Theme.spacingXS
        visible: !!root.svc && (root.svc.installing || root.svc.installError !== "" || root.svc.installProgress > 0)

        Rectangle {
            width: parent.width
            height: 6
            radius: 3
            color: Theme.surfaceContainerHighest
            Rectangle {
                width: parent.width * Math.max(0, Math.min(1, (root.svc ? root.svc.installProgress : 0) / 100))
                height: parent.height
                radius: 3
                color: root.svc && root.svc.installError ? Theme.error : Theme.primary
                Behavior on width {
                    NumberAnimation {
                        duration: 300
                    }
                }
            }
        }
        StyledText {
            width: parent.width
            elide: Text.ElideRight
            text: root.svc ? (root.svc.installError ? root.svc.installError : root.svc.installMessage) : ""
            color: root.svc && root.svc.installError ? Theme.error : Theme.surfaceText
            font.pixelSize: Theme.fontSizeSmall
        }
        StyledRect {
            width: parent.width
            height: root.compact ? 64 : 110
            radius: Theme.cornerRadiusS
            color: Theme.surfaceContainerHighest
            visible: root.svc && root.svc.installLog.length > 0
            clip: true

            StyledText {
                anchors.fill: parent
                anchors.margins: Theme.spacingS
                verticalAlignment: Text.AlignBottom
                text: root.svc ? root.svc.installLog.slice(root.compact ? -4 : -7).join("\n") : ""
                font.family: Theme.monoFontFamily
                font.pixelSize: Theme.fontSizeSmall - 1
                color: Theme.surfaceVariantText
                elide: Text.ElideRight
            }
        }
    }

    Row {
        spacing: Theme.spacingS

        DButton {
            text: root.svc && root.svc.installing ? I18n.trFor("duxOcr", "Installing…") : I18n.trFor("duxOcr", "Install")
            iconName: "download"
            busy: !!root.svc && root.svc.installing
            enabled: !!root.svc && !root.svc.installing
            onClicked: root.svc.runInstall([])
        }
        DButton {
            visible: !!root.svc && root.svc.installing
            text: I18n.trFor("duxOcr", "Cancel")
            backgroundColor: Theme.surfaceContainerHighest
            textColor: Theme.surfaceText
            onClicked: root.svc.cancelInstall()
        }
        DButton {
            visible: !!root.svc && !root.svc.installing
            text: I18n.trFor("duxOcr", "Check again")
            iconName: "refresh"
            backgroundColor: Theme.surfaceContainerHighest
            textColor: Theme.surfaceText
            onClicked: root.svc.refreshStatus()
        }
    }
}
