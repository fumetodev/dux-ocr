import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets
import qs.Modules.Plugins
import "./ui"

PluginSettings {
    id: root
    pluginId: "duxOcr"

    readonly property var svc: PluginService.pluginDaemonInstances["duxOcr"] ?? null
    readonly property var st: svc ? svc.backendStatus : null
    property int scriptsRev: 0

    function currentScripts() {
        scriptsRev;
        return (loadValue("scripts", "default") || "default").split(",").filter(s => s);
    }
    function setScripts(list) {
        if (list.length === 0)
            list = ["default"];
        saveValue("scripts", list.join(","));
        scriptsRev += 1;
    }

    component CopyLine: StyledRect {
        id: cl
        property string label: ""
        property string value: ""
        width: parent ? parent.width : 300
        height: Math.max(40, clText.implicitHeight + Theme.spacingS * 2)
        radius: Theme.cornerRadiusS
        color: Theme.surfaceContainerHighest

        StyledText {
            id: clText
            anchors.left: parent.left
            anchors.right: clBtn.left
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: Theme.spacingS
            text: (cl.label ? cl.label + "\n" : "") + cl.value
            font.family: Theme.monoFontFamily
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceText
            wrapMode: Text.WrapAnywhere
        }
        DActionButton {
            id: clBtn
            anchors.right: parent.right
            anchors.rightMargin: Theme.spacingXS
            anchors.verticalCenter: parent.verticalCenter
            iconName: "content_copy"
            tooltipText: I18n.trFor("duxOcr", "Copy")
            onClicked: {
                Quickshell.execDetached(["dms", "cl", "copy", cl.value]);
                ToastService.showInfo(I18n.trFor("duxOcr", "Copied to clipboard"));
            }
        }
    }

    component InfoLine: Row {
        property string label: ""
        property string value: ""
        property color valueColor: Theme.surfaceText
        width: parent ? parent.width : 300
        spacing: Theme.spacingS
        StyledText {
            width: 150
            text: parent.label
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
        }
        StyledText {
            width: parent.width - 150 - Theme.spacingS
            text: parent.value
            color: parent.valueColor
            font.pixelSize: Theme.fontSizeSmall
            elide: Text.ElideMiddle
        }
    }

    // ------------------------------------------------------------ engine
    SettingsSection {
        title: I18n.trFor("duxOcr", "OCR engine")
        icon: "memory"
        subtitle: I18n.trFor("duxOcr", "PaddleOCR PP-OCRv6 small (detection + recognition), converted to ONNX and run with ONNX Runtime on the CPU.")

        StyledText {
            width: parent.width
            visible: !root.svc
            wrapMode: Text.WordWrap
            text: I18n.trFor("duxOcr", "Enable the plugin to manage the OCR engine.")
            color: Theme.warning
        }

        SetupPanel {
            width: parent.width
            visible: !!root.svc && root.svc.statusKnown && !root.svc.installed
            svc: root.svc
            compact: true
        }

        Column {
            width: parent.width
            spacing: Theme.spacingXS
            visible: !!root.st && root.st.ok === true

            InfoLine {
                label: I18n.trFor("duxOcr", "Status")
                value: root.st && root.st.server && root.st.server.running ? I18n.trFor("duxOcr", "Ready · model loaded in memory (pid %1)").arg(root.st.server.pid) : I18n.trFor("duxOcr", "Ready · loads on the next scan")
                valueColor: Theme.primary
            }
            InfoLine {
                label: I18n.trFor("duxOcr", "Model")
                value: root.st && root.st.model ? (root.st.model.family || "") + " " + (root.st.model.tier || "") + "  (" + (root.st.models_size_mb || 0) + " MB on disk)" : ""
            }
            InfoLine {
                label: I18n.trFor("duxOcr", "Converted")
                value: root.st && root.st.model ? (root.st.model.converted_at || "").replace("T", " ") : ""
            }
            InfoLine {
                label: I18n.trFor("duxOcr", "Runtime")
                value: root.st ? "Python " + root.st.python + " · ONNX Runtime " + (root.st.deps ? root.st.deps.onnxruntime : "?") + " · OpenCV " + (root.st.deps ? root.st.deps.cv2 : "?") : ""
            }
            InfoLine {
                label: I18n.trFor("duxOcr", "Location")
                value: root.st ? root.st.data_dir : ""
            }
            InfoLine {
                visible: !!root.st && !!root.st.tools && !root.st.tools.dms && !root.st.tools.grim
                label: I18n.trFor("duxOcr", "Warning")
                value: I18n.trFor("duxOcr", "No screenshot tool found (dms or grim)")
                valueColor: Theme.error
            }
        }

        SetupPanel {
            width: parent.width
            visible: !!root.svc && root.svc.installing && root.svc.installed
            svc: root.svc
            compact: true
        }

        Flow {
            width: parent.width
            spacing: Theme.spacingS
            visible: !!root.svc && root.svc.installed

            DButton {
                text: I18n.trFor("duxOcr", "Refresh")
                iconName: "refresh"
                backgroundColor: Theme.surfaceContainerHighest
                textColor: Theme.surfaceText
                onClicked: root.svc.refreshStatus()
            }
            DButton {
                text: I18n.trFor("duxOcr", "Load model now")
                iconName: "bolt"
                backgroundColor: Theme.surfaceContainerHighest
                textColor: Theme.surfaceText
                onClicked: root.svc.warmup()
            }
            DButton {
                text: I18n.trFor("duxOcr", "Unload model")
                iconName: "power_settings_new"
                enabled: !!root.st && !!root.st.server && root.st.server.running
                backgroundColor: Theme.surfaceContainerHighest
                textColor: Theme.surfaceText
                onClicked: root.svc.stopServer()
            }
            DButton {
                text: I18n.trFor("duxOcr", "Reinstall")
                iconName: "build"
                enabled: !root.svc.installing
                backgroundColor: Theme.surfaceContainerHighest
                textColor: Theme.surfaceText
                onClicked: root.svc.runInstall(["--force"])
            }
            DButton {
                id: uninstallBtn
                property bool armed: false
                text: armed ? I18n.trFor("duxOcr", "Click again to remove everything") : I18n.trFor("duxOcr", "Uninstall engine")
                iconName: "delete_forever"
                enabled: !root.svc.installing
                backgroundColor: Theme.errorContainer
                textColor: Theme.error
                onClicked: {
                    if (!armed) {
                        armed = true;
                        disarm.restart();
                        return;
                    }
                    armed = false;
                    root.svc.runInstall(["--uninstall"]);
                }
                Timer {
                    id: disarm
                    interval: 4000
                    onTriggered: uninstallBtn.armed = false
                }
            }
        }
    }

    // -------------------------------------------------------- languages
    SettingsSection {
        title: I18n.trFor("duxOcr", "Languages")
        icon: "translate"
        subtitle: I18n.trFor("duxOcr", "PP-OCRv6 reads Chinese (simplified and traditional), English, Japanese and Western-European Latin text with one model. Other scripts need an extra recognizer (a PP-OCRv5 language model). Enabled extra recognizers are used automatically for lines the main model cannot read.")
        visible: !!root.svc && root.svc.installed

        Repeater {
            model: root.st && root.st.packs_available ? Object.keys(root.st.packs_available) : []
            delegate: Item {
                id: packRow
                required property string modelData
                readonly property var info: root.st.packs_available[modelData]
                readonly property bool isInstalled: !!root.st.packs_installed && !!root.st.packs_installed[modelData]
                readonly property bool isActive: root.currentScripts().indexOf(modelData) >= 0
                width: parent.width
                height: Math.max(packText.implicitHeight, packActions.height)

                Column {
                    id: packText
                    anchors.left: parent.left
                    anchors.right: packActions.left
                    anchors.rightMargin: Theme.spacingM
                    anchors.verticalCenter: parent.verticalCenter
                    StyledText {
                        text: packRow.info.label
                        color: Theme.surfaceText
                        font.weight: Font.Medium
                    }
                    StyledText {
                        width: parent.width
                        text: packRow.info.languages
                        color: Theme.surfaceVariantText
                        font.pixelSize: Theme.fontSizeSmall
                        wrapMode: Text.WordWrap
                    }
                }
                Row {
                    id: packActions
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.spacingS

                    DButton {
                        visible: !packRow.isInstalled
                        text: I18n.trFor("duxOcr", "Download")
                        iconName: "download"
                        enabled: !root.svc.installing
                        backgroundColor: Theme.surfaceContainerHighest
                        textColor: Theme.surfaceText
                        onClicked: root.svc.runInstall(["--packs-only", packRow.modelData])
                    }
                    DToggle {
                        visible: packRow.isInstalled
                        checked: packRow.isActive
                        onToggled: checked => {
                            let list = root.currentScripts().filter(s => s !== packRow.modelData);
                            if (checked)
                                list.push(packRow.modelData);
                            if (list.indexOf("default") < 0 && !checked)
                                list.unshift("default");
                            root.setScripts(list);
                        }
                    }
                }
            }
        }

        StyledText {
            width: parent.width
            wrapMode: Text.WordWrap
            text: I18n.trFor("duxOcr", "Note: Vietnamese with stacked diacritics (ế, ộ, ẵ …) is not covered by any PaddleOCR model; the main model returns the letters without those marks.")
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
        }
    }

    // ------------------------------------------------------ recognition
    SettingsSection {
        title: I18n.trFor("duxOcr", "Recognition")
        icon: "document_scanner"

        SelectionSetting {
            settingKey: "detection"
            label: I18n.trFor("duxOcr", "Detection quality")
            description: I18n.trFor("duxOcr", "Accurate enlarges small images more before looking for text (slower, better for tiny text).")
            options: [
                {
                    "label": I18n.trFor("duxOcr", "Fast"),
                    "value": "fast"
                },
                {
                    "label": I18n.trFor("duxOcr", "Balanced"),
                    "value": "balanced"
                },
                {
                    "label": I18n.trFor("duxOcr", "Accurate"),
                    "value": "accurate"
                }
            ]
            defaultValue: "balanced"
        }
        SliderSetting {
            settingKey: "minConfidence"
            label: I18n.trFor("duxOcr", "Minimum confidence")
            description: I18n.trFor("duxOcr", "Text boxes recognised with lower confidence are discarded (removes noise from icons and graphics).")
            minimum: 0
            maximum: 95
            defaultValue: 50
            unit: "%"
        }
        ToggleSetting {
            settingKey: "upscaleSmall"
            label: I18n.trFor("duxOcr", "Enlarge tiny captures")
            description: I18n.trFor("duxOcr", "Upscale very small selections (a single word or line) before recognition.")
            defaultValue: true
        }
        ToggleSetting {
            settingKey: "rotate180"
            label: I18n.trFor("duxOcr", "Read upside-down text")
            description: I18n.trFor("duxOcr", "Retry low-confidence lines rotated by 180°. Slightly slower.")
            defaultValue: false
        }
        ToggleSetting {
            settingKey: "grayscale"
            label: I18n.trFor("duxOcr", "Convert to grayscale")
            description: I18n.trFor("duxOcr", "Can help with colourful backgrounds or coloured text.")
            defaultValue: false
        }
    }

    // ----------------------------------------------------------- window
    SettingsSection {
        title: I18n.trFor("duxOcr", "Window")
        icon: "web_asset"

        SelectionSetting {
            settingKey: "displayMode"
            label: I18n.trFor("duxOcr", "Open Dux OCR as")
            description: I18n.trFor("duxOcr", "Popout: drops down from the bar icon. Overlay: a window centred on the screen that closes with its X button, Escape, a click outside it (including on the bar icon) or Alt+Tab. Closing either one keeps the current scan and your edits.")
            options: [
                {
                    "label": I18n.trFor("duxOcr", "Popout under the bar"),
                    "value": "popout"
                },
                {
                    "label": I18n.trFor("duxOcr", "Centred overlay"),
                    "value": "overlay"
                }
            ]
            defaultValue: "popout"
        }
        ToggleSetting {
            settingKey: "overlayDim"
            label: I18n.trFor("duxOcr", "Dim the screen behind the overlay")
            description: I18n.trFor("duxOcr", "Follows the shell's \"darken background\" setting for dialogs.")
            defaultValue: true
        }
        ToggleSetting {
            settingKey: "overlayCloseOnFocusLoss"
            label: I18n.trFor("duxOcr", "Close the overlay when another window is focused")
            description: I18n.trFor("duxOcr", "For example with Alt+Tab. Turn off to keep it open until you close it yourself.")
            defaultValue: true
        }
        SelectionSetting {
            settingKey: "panelSize"
            label: I18n.trFor("duxOcr", "Size")
            options: [
                {
                    "label": I18n.trFor("duxOcr", "Compact (600 × 720)"),
                    "value": "compact"
                },
                {
                    "label": I18n.trFor("duxOcr", "Comfortable (680 × 820)"),
                    "value": "comfortable"
                },
                {
                    "label": I18n.trFor("duxOcr", "Large (840 × 940)"),
                    "value": "large"
                }
            ]
            defaultValue: "comfortable"
        }
        SliderSetting {
            settingKey: "collapsedHeight"
            label: I18n.trFor("duxOcr", "Image strip height")
            description: I18n.trFor("duxOcr", "How much of the scanned image is shown above the text before you expand it.")
            minimum: 120
            maximum: 480
            defaultValue: 220
            unit: "px"
        }
    }

    // ----------------------------------------------------------- output
    SettingsSection {
        title: I18n.trFor("duxOcr", "Output")
        icon: "notes"

        SelectionSetting {
            settingKey: "outputMode"
            label: I18n.trFor("duxOcr", "Text layout")
            description: I18n.trFor("duxOcr", "Line by line: one line per row. Paragraphs: wrapped lines are joined. Keep layout: indentation and spacing preserved (code, tables). Single line: everything joined.")
            options: [
                {
                    "label": I18n.trFor("duxOcr", "Line by line"),
                    "value": "lines"
                },
                {
                    "label": I18n.trFor("duxOcr", "Paragraphs"),
                    "value": "paragraphs"
                },
                {
                    "label": I18n.trFor("duxOcr", "Keep layout"),
                    "value": "layout"
                },
                {
                    "label": I18n.trFor("duxOcr", "Single line"),
                    "value": "single"
                }
            ]
            defaultValue: "lines"
        }
        ToggleSetting {
            settingKey: "detectColumns"
            label: I18n.trFor("duxOcr", "Detect columns")
            description: I18n.trFor("duxOcr", "Read multi-column documents column by column instead of across the page.")
            defaultValue: false
        }
        ToggleSetting {
            settingKey: "autoCopy"
            label: I18n.trFor("duxOcr", "Copy text automatically")
            description: I18n.trFor("duxOcr", "Put the recognised text on the clipboard after every scan.")
            defaultValue: true
        }
        SelectionSetting {
            settingKey: "notifyStyle"
            label: I18n.trFor("duxOcr", "Feedback")
            description: I18n.trFor("duxOcr", "How to report finished scans. Errors are always shown.")
            options: [
                {
                    "label": I18n.trFor("duxOcr", "Toast"),
                    "value": "toast"
                },
                {
                    "label": I18n.trFor("duxOcr", "Notification"),
                    "value": "notification"
                },
                {
                    "label": I18n.trFor("duxOcr", "None"),
                    "value": "none"
                }
            ]
            defaultValue: "toast"
        }
        ToggleSetting {
            settingKey: "wrapText"
            label: I18n.trFor("duxOcr", "Wrap long lines in the editor")
            defaultValue: true
        }
        ToggleSetting {
            settingKey: "monoFont"
            label: I18n.trFor("duxOcr", "Monospace editor font")
            description: I18n.trFor("duxOcr", "Always on for the Keep layout mode.")
            defaultValue: false
        }
    }

    // --------------------------------------------------- bar & shortcuts
    SettingsSection {
        title: I18n.trFor("duxOcr", "Bar icon & shortcuts")
        icon: "keyboard"

        SelectionSetting {
            settingKey: "rightClickAction"
            label: I18n.trFor("duxOcr", "Right-click action")
            options: [
                {
                    "label": I18n.trFor("duxOcr", "Scan a screen region"),
                    "value": "region"
                },
                {
                    "label": I18n.trFor("duxOcr", "Scan the focused window"),
                    "value": "window"
                },
                {
                    "label": I18n.trFor("duxOcr", "Scan the whole screen"),
                    "value": "full"
                },
                {
                    "label": I18n.trFor("duxOcr", "Scan the clipboard image"),
                    "value": "clipboard"
                },
                {
                    "label": I18n.trFor("duxOcr", "Repeat the last region"),
                    "value": "last"
                },
                {
                    "label": I18n.trFor("duxOcr", "Open the popout"),
                    "value": "popout"
                }
            ]
            defaultValue: "region"
        }
        ToggleSetting {
            settingKey: "openPopoutAfterQuickScan"
            label: I18n.trFor("duxOcr", "Show the result after a right-click scan")
            description: I18n.trFor("duxOcr", "Otherwise the text is just copied and a toast is shown.")
            defaultValue: false
        }
        ToggleSetting {
            settingKey: "openPopoutAfterShortcut"
            label: I18n.trFor("duxOcr", "Show the result after a keyboard-shortcut scan")
            defaultValue: false
        }
        ToggleSetting {
            settingKey: "regionNoConfirm"
            label: I18n.trFor("duxOcr", "Capture region on mouse release")
            description: I18n.trFor("duxOcr", "Skip the Enter/Space confirmation of the region selector.")
            defaultValue: false
        }
        SliderSetting {
            settingKey: "captureDelay"
            label: I18n.trFor("duxOcr", "Delay for window/screen capture")
            description: I18n.trFor("duxOcr", "Time to open a menu or tooltip before the capture.")
            minimum: 0
            maximum: 10
            defaultValue: 0
            unit: "s"
        }

        StyledText {
            width: parent.width
            wrapMode: Text.WordWrap
            text: I18n.trFor("duxOcr", "Keyboard shortcuts — add to the binds { } section of your niri config (~/.config/niri/config.kdl):")
            color: Theme.surfaceText
            font.pixelSize: Theme.fontSizeSmall
        }
        StyledText {
            width: parent.width
            wrapMode: Text.WordWrap
            text: I18n.trFor("duxOcr", "Snip: drag a box over some text and let go; the text is copied straight to the clipboard.")
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
        }
        CopyLine {
            value: "Mod+Shift+T { spawn \"dms\" \"ipc\" \"call\" \"duxOcr\" \"snip\"; }"
        }
        StyledText {
            width: parent.width
            wrapMode: Text.WordWrap
            text: I18n.trFor("duxOcr", "Region, using the settings above:")
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
        }
        CopyLine {
            value: "Mod+Shift+R { spawn \"dms\" \"ipc\" \"call\" \"duxOcr\" \"region\"; }"
        }
        CopyLine {
            value: "Mod+Shift+Y { spawn \"dms\" \"ipc\" \"call\" \"duxOcr\" \"clipboard\"; }"
        }
        StyledText {
            width: parent.width
            wrapMode: Text.WordWrap
            text: I18n.trFor("duxOcr", "Other IPC calls: region, window, screen, last, file <path>, toggle, overlay, history, copyLast, lastText, status. The standalone command (works without the shell, e.g. in scripts):")
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
        }
        CopyLine {
            value: "duxocr scan --source region --no-confirm --copy --notify"
        }
    }

    // ------------------------------------------------------ performance
    SettingsSection {
        title: I18n.trFor("duxOcr", "Performance")
        icon: "speed"

        SliderSetting {
            settingKey: "threads"
            label: I18n.trFor("duxOcr", "CPU threads")
            description: I18n.trFor("duxOcr", "0 = automatic (up to 4; more threads rarely help models this small).")
            minimum: 0
            maximum: 16
            defaultValue: 0
        }
        SelectionSetting {
            settingKey: "idleTimeout"
            label: I18n.trFor("duxOcr", "Keep the model loaded")
            description: I18n.trFor("duxOcr", "A loaded model answers in a fraction of a second; unloading frees about 150 MB of RAM.")
            options: [
                {
                    "label": I18n.trFor("duxOcr", "No (load for every scan)"),
                    "value": "0"
                },
                {
                    "label": I18n.trFor("duxOcr", "1 minute"),
                    "value": "60"
                },
                {
                    "label": I18n.trFor("duxOcr", "5 minutes"),
                    "value": "300"
                },
                {
                    "label": I18n.trFor("duxOcr", "15 minutes"),
                    "value": "900"
                },
                {
                    "label": I18n.trFor("duxOcr", "1 hour"),
                    "value": "3600"
                },
                {
                    "label": I18n.trFor("duxOcr", "Always"),
                    "value": "-1"
                }
            ]
            defaultValue: "300"
        }
        ToggleSetting {
            settingKey: "preloadOnStartup"
            label: I18n.trFor("duxOcr", "Load the model when the shell starts")
            defaultValue: false
        }
    }

    // ----------------------------------------------------------- history
    SettingsSection {
        title: I18n.trFor("duxOcr", "History")
        icon: "history"

        ToggleSetting {
            settingKey: "historyEnabled"
            label: I18n.trFor("duxOcr", "Keep a history of scans")
            description: I18n.trFor("duxOcr", "Stored privately in ~/.local/state/dux-ocr.")
            defaultValue: true
        }
        SliderSetting {
            settingKey: "historyLimit"
            label: I18n.trFor("duxOcr", "Number of scans to keep")
            minimum: 5
            maximum: 200
            defaultValue: 30
        }
        ToggleSetting {
            settingKey: "historyImages"
            label: I18n.trFor("duxOcr", "Keep the scanned images")
            description: I18n.trFor("duxOcr", "Needed to show previews and boxes for older scans.")
            defaultValue: true
        }
        DButton {
            text: I18n.trFor("duxOcr", "Clear history")
            iconName: "delete_sweep"
            enabled: !!root.svc && root.svc.installed
            backgroundColor: Theme.errorContainer
            textColor: Theme.error
            onClicked: root.svc.clearHistory()
        }
    }

    // ------------------------------------------------------------- about
    SettingsSection {
        title: I18n.trFor("duxOcr", "About")
        icon: "info"

        StyledText {
            width: parent.width
            wrapMode: Text.WordWrap
            text: I18n.trFor("duxOcr", "Dux OCR runs PaddleOCR PP-OCRv6 locally on your CPU. MIT licensed. Models: PaddlePaddle/PP-OCRv6_small_det and PP-OCRv6_small_rec (Apache-2.0).")
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
        }
        Row {
            spacing: Theme.spacingS
            DButton {
                text: "GitHub"
                iconName: "open_in_new"
                backgroundColor: Theme.surfaceContainerHighest
                textColor: Theme.surfaceText
                onClicked: Qt.openUrlExternally("https://github.com/fumetodev/dux-ocr")
            }
            DButton {
                text: "PaddleOCR"
                iconName: "open_in_new"
                backgroundColor: Theme.surfaceContainerHighest
                textColor: Theme.surfaceText
                onClicked: Qt.openUrlExternally("https://github.com/PaddlePaddle/PaddleOCR")
            }
            DButton {
                text: I18n.trFor("duxOcr", "Model card")
                iconName: "open_in_new"
                backgroundColor: Theme.surfaceContainerHighest
                textColor: Theme.surfaceText
                onClicked: Qt.openUrlExternally("https://huggingface.co/PaddlePaddle/PP-OCRv6_small_rec_safetensors")
            }
        }
    }

    Component.onCompleted: {
        if (svc)
            svc.refreshStatus();
    }
}
