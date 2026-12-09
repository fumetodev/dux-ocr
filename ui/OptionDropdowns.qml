import QtQuick
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets

// Text layout mode + recognition language. Changing either re-reads the current
// image (when there is one) without capturing again.
Row {
    id: root

    property var svc: null
    property bool reprocessOnChange: true
    // Set inside the overlay so its menus count as part of it (focus, outside clicks)
    property var transientSurfaceTracker: null

    spacing: Theme.spacingXS

    readonly property var modes: [
        {
            "value": "lines",
            "label": I18n.trFor("duxOcr", "Line by line")
        },
        {
            "value": "paragraphs",
            "label": I18n.trFor("duxOcr", "Paragraphs")
        },
        {
            "value": "layout",
            "label": I18n.trFor("duxOcr", "Keep layout")
        },
        {
            "value": "single",
            "label": I18n.trFor("duxOcr", "Single line")
        }
    ]

    function reprocess(overrides) {
        if (root.reprocessOnChange && root.svc && root.svc.result && !root.svc.busy)
            Qt.callLater(() => root.svc.reprocess(overrides));
    }

    DDropdown {
        id: modeDrop
        anchors.verticalCenter: parent.verticalCenter
        transientSurfaceTracker: root.transientSurfaceTracker
        compactMode: true
        dropdownWidth: 150
        options: root.modes.map(m => m.label)
        currentValue: {
            const m = root.modes.find(x => x.value === (root.svc ? root.svc.outputMode : "lines"));
            return m ? m.label : root.modes[0].label;
        }
        onValueChanged: value => {
            const m = root.modes.find(x => x.label === value);
            if (!m || !root.svc || m.value === root.svc.outputMode)
                return;
            PluginService.savePluginData("duxOcr", "outputMode", m.value);
            root.reprocess({
                "mode": m.value
            });
        }
    }

    DDropdown {
        id: scriptDrop
        anchors.verticalCenter: parent.verticalCenter
        transientSurfaceTracker: root.transientSurfaceTracker
        visible: !!root.svc && root.svc.installedScripts.length > 1
        compactMode: true
        dropdownWidth: 180
        options: root.svc ? root.svc.installedScripts.map(s => s.label) : []
        currentValue: {
            if (!root.svc)
                return "";
            const first = root.svc.scripts.split(",")[0];
            const m = root.svc.installedScripts.find(s => s.value === first);
            return m ? m.label : "";
        }
        onValueChanged: value => {
            if (!root.svc)
                return;
            const m = root.svc.installedScripts.find(s => s.label === value);
            if (!m || root.svc.scripts.split(",")[0] === m.value)
                return;
            const rest = root.svc.scripts.split(",").filter(x => x && x !== m.value);
            PluginService.savePluginData("duxOcr", "scripts", [m.value].concat(m.value === "default" ? rest : rest.filter(x => x !== "default")).join(","));
            root.reprocess({});
        }
    }
}
