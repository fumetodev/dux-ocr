import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Common
import qs.Services
import qs.Modules.Plugins
import qs.Modals.Common
import qs.Modals.FileBrowser
import "./ui"

// Daemon surface: one instance per shell. Owns all OCR state (so every bar
// widget on every monitor shows the same result), runs the Python backend,
// manages history/installation and exposes the `duxOcr` IPC target:
//
//   dms ipc call duxOcr snip        drag a box, release: text is copied
//   dms ipc call duxOcr region      select a region and OCR it
//   dms ipc call duxOcr window      OCR the focused window
//   dms ipc call duxOcr screen      OCR the focused output
//   dms ipc call duxOcr clipboard   OCR the image in the clipboard
//   dms ipc call duxOcr file PATH   OCR an image file
//   dms ipc call duxOcr toggle      open/close the popout (or overlay)
//   dms ipc call duxOcr copyLast    copy the last result again
PluginComponent {
    id: root

    property var popoutService: null

    // ------------------------------------------------------------- paths
    readonly property string homeDir: Quickshell.env("HOME") || ""
    readonly property string dataDir: (Quickshell.env("XDG_DATA_HOME") || (homeDir + "/.local/share")) + "/dux-ocr"
    readonly property string venvPython: dataDir + "/venv/bin/python"
    readonly property string pluginDir: {
        let u = Qt.resolvedUrl(".").toString();
        if (u.startsWith("file://"))
            u = u.substring(7);
        if (u.endsWith("/"))
            u = u.slice(0, -1);
        return decodeURIComponent(u);
    }
    readonly property string backendScript: pluginDir + "/backend/duxocr.py"
    readonly property string installScript: pluginDir + "/install.sh"

    // ---------------------------------------------------------- settings
    function setting(key, fallback) {
        const v = pluginData ? pluginData[key] : undefined;
        return (v === undefined || v === null || v === "") ? fallback : v;
    }
    readonly property bool autoCopy: setting("autoCopy", true)
    readonly property string notifyStyle: setting("notifyStyle", "toast")
    readonly property bool openPopoutAfterShortcut: setting("openPopoutAfterShortcut", false)
    readonly property string outputMode: setting("outputMode", "lines")
    readonly property string scripts: setting("scripts", "default")
    readonly property string displayMode: setting("displayMode", "popout")   // popout | overlay
    readonly property bool useOverlay: displayMode === "overlay"
    readonly property real collapsedHeight: Number(setting("collapsedHeight", 220))
    readonly property bool useMonoFont: setting("monoFont", false) || (!!result && result.mode === "layout")
    readonly property var panelSize: {
        switch (setting("panelSize", "comfortable")) {
        case "compact":
            return {
                "w": 600,
                "h": 720
            };
        case "large":
            return {
                "w": 840,
                "h": 940
            };
        default:
            return {
                "w": 680,
                "h": 820
            };
        }
    }

    // UI state, kept here so closing the popout/overlay never loses it
    property int currentTab: 0               // 0 scan, 1 history
    property string textView: "text"         // text | lines
    property int selectedLine: -1            // focused line (index into result.items), kept in view
    property var selectedLines: []           // all selected lines, ascending
    property int selectionAnchor: -1         // where a Shift+click range starts
    property bool imageExpanded: false
    property bool showBoxes: true
    readonly property bool overlayVisible: overlay.shouldBeVisible
    readonly property var overlayModal: overlay

    // ------------------------------------------------------------- state
    readonly property bool busy: scanProc.running || _pending !== null || captureDelayTimer.running
    property string phase: ""               // capture | ocr
    property var result: null               // last backend result (JSON)
    property string resultText: ""          // editable text shown in the popout
    property string lastError: ""
    property int revision: 0                // bumps on every new result (image cache busting)
    property var historyEntries: []
    property var backendStatus: null
    property bool statusKnown: false
    readonly property bool installed: statusKnown && !!backendStatus && backendStatus.ok === true
    property bool installing: installProc.running
    property int installProgress: 0
    property string installMessage: ""
    property var installLog: []
    property string installError: ""
    property var fileQueue: []
    property int batchTotal: 0
    property int batchDone: 0
    property string batchText: ""
    property var widgets: []

    readonly property var installedScripts: {
        const out = [{
                "value": "default",
                "label": I18n.trFor("duxOcr", "Multilingual (v6)")
            }];
        const packs = backendStatus?.packs_installed ?? {};
        for (const k of Object.keys(packs))
            out.push({
                "value": k,
                "label": packs[k].label || k
            });
        return out;
    }

    signal popoutRequested                  // bar widgets: open the popout
    signal closePopoutsRequested
    signal scanFinished(bool ok)

    // ------------------------------------------------------- widget hooks
    function registerWidget(w) {
        if (widgets.indexOf(w) < 0)
            widgets = widgets.concat([w]);
    }
    function unregisterWidget(w) {
        widgets = widgets.filter(x => x !== w);
    }
    // The widget instance that should show the popout: the one on the focused output.
    function preferredWidget() {
        const live = widgets.filter(w => w && Qt.isQtObject(w));
        if (live.length === 0)
            return null;
        const focused = CompositorService.isNiri ? NiriService.currentOutput : "";
        if (focused) {
            const m = live.find(w => w.parentScreen && w.parentScreen.name === focused);
            if (m)
                return m;
        }
        return live[0];
    }
    function anyPopoutOpen() {
        return overlayVisible || widgets.some(w => w && Qt.isQtObject(w) && w.interactionActive);
    }

    // ------------------------------------------------- showing the UI
    // Opens the interface the way the user chose: bar popout or centred overlay.
    function showUi() {
        if (useOverlay) {
            closePopoutsRequested();
            if (!overlay.shouldBeVisible)
                overlay.open();
        } else {
            popoutRequested();
        }
    }
    function hideUi(instant) {
        closePopoutsRequested();
        if (overlay.shouldBeVisible) {
            if (instant)
                overlay.instantClose();
            else
                overlay.close();
        }
    }
    function toggleUi() {
        if (anyPopoutOpen()) {
            hideUi(false);
            return;
        }
        showUi();
    }
    function showHistory() {
        refreshHistory();
        currentTab = 1;
        showUi();
    }

    // Click: select one line. Shift: select the range from the last clicked line.
    // Ctrl: add or remove one line.
    function selectLine(index, fromImage, modifiers) {
        const mods = modifiers || 0;
        if ((mods & Qt.ShiftModifier) && selectionAnchor >= 0) {
            const a = Math.min(selectionAnchor, index), b = Math.max(selectionAnchor, index);
            const range = [];
            for (let i = a; i <= b; i++)
                range.push(i);
            selectedLines = range;
        } else if (mods & Qt.ControlModifier) {
            selectedLines = selectedLines.indexOf(index) >= 0 ? selectedLines.filter(i => i !== index) : selectedLines.concat([index]).sort((x, y) => x - y);
            selectionAnchor = index;
        } else {
            selectedLines = [index];
            selectionAnchor = index;
        }
        selectedLine = index;
        if (fromImage && textView !== "lines")
            setTextView("lines");
    }
    function selectAllLines() {
        const n = result && result.items ? result.items.length : 0;
        const all = [];
        for (let i = 0; i < n; i++)
            all.push(i);
        selectedLines = all;
        selectionAnchor = 0;
    }
    function clearLineSelection() {
        selectedLines = [];
        selectionAnchor = -1;
        selectedLine = -1;
    }
    function isLineSelected(index) {
        return selectedLines.indexOf(index) >= 0;
    }
    // The selected lines' text, top to bottom, one per line
    function selectedLinesText() {
        const items = result && result.items ? result.items : [];
        return selectedLines.filter(i => i < items.length).map(i => items[i].text).join("\n");
    }
    function setTextView(v) {
        textView = v;
        PluginService.savePluginData("duxOcr", "textView", v);
    }
    function setShowBoxes(v) {
        showBoxes = v;
        PluginService.savePluginData("duxOcr", "showBoxes", v);
    }
    onRevisionChanged: {
        clearLineSelection();
        imageExpanded = false;
    }

    function startSource(source) {
        if (source === "file") {
            openFileDialog();
            return;
        }
        scan(source, {
            "reopen": true
        });
    }

    function dropToPaths(drop) {
        let urls = [];
        if (drop.hasUrls)
            urls = drop.urls.map(u => u.toString());
        else if (drop.hasText)
            urls = drop.text.split("\n").map(s => s.trim()).filter(s => s.length > 0);
        return urls.map(u => u.startsWith("file://") ? decodeURIComponent(u.substring(7)) : u);
    }
    function scanDrop(drop) {
        const paths = dropToPaths(drop);
        if (paths.length)
            scanFiles(paths, {
                "showPopout": true
            });
    }

    function openFileDialog() {
        hideUi(true);
        fileBrowser.open();
    }
    function openSaveDialog() {
        hideUi(true);
        saveBrowser.open();
    }
    function openSettings() {
        hideUi(false);
        Quickshell.execDetached(["dms", "ipc", "call", "settings", "openWith", "plugin:duxOcr"]);
    }

    // ----------------------------------------------------------- helpers
    function trimArgs(a) {
        return a.filter(x => x !== null && x !== undefined && x !== "");
    }
    function backendCmd(args) {
        return [venvPython, backendScript].concat(args);
    }
    function idleArg() {
        return String(setting("idleTimeout", "300"));
    }
    function threadsArg() {
        return String(setting("threads", 0));
    }

    // Short feedback shown in the panel header ("Copied", errors...). Used instead of a
    // toast while the panel is open, because a shell toast closes open popouts.
    property string flashText: ""
    property bool flashIsError: false
    function flash(text, isError) {
        flashText = text;
        flashIsError = !!isError;
        flashTimer.restart();
    }
    Timer {
        id: flashTimer
        interval: 2200
        onTriggered: root.flashText = ""
    }

    function notify(summary, body, isError) {
        if (anyPopoutOpen()) {
            flash(body ? summary + " · " + body : summary, isError);
            return;
        }
        if (notifyStyle === "none" && !isError)
            return;
        if (notifyStyle === "notification") {
            Quickshell.execDetached(trimArgs(["dms", "notify", "-a", "Dux OCR", "-e", summary, body || ""]));
            return;
        }
        if (isError)
            ToastService.showError(summary, body || "");
        else
            ToastService.showInfo(summary, body || "");
    }

    function copyText(text, quiet) {
        if (!text)
            return;
        Quickshell.execDetached(["dms", "cl", "copy", text]);
        if (quiet)
            return;
        const what = text.indexOf("\n") < 0 && text.length < 60 ? "“" + text + "”" : I18n.trFor("duxOcr", "%1 characters").arg(text.length);
        if (anyPopoutOpen())
            flash(I18n.trFor("duxOcr", "Copied %1").arg(what), false);
        else
            ToastService.showInfo(I18n.trFor("duxOcr", "Copied to clipboard"));
    }

    // ---------------------------------------------------------- scanning
    // source: region | window | full | all | last | clipboard | file
    // opts:   { input, shortcut, mode, script, silent, batch }
    property var _pending: null

    function scan(source, opts) {
        opts = opts || {};
        if (!statusKnown) {
            refreshStatus();
        } else if (!installed) {
            ToastService.showError(I18n.trFor("duxOcr", "Dux OCR is not set up yet"), I18n.trFor("duxOcr", "Open the plugin popout or settings and press Install."));
            showUi();
            return false;
        }
        if (busy) {
            if (source === "file" && opts.input) {
                fileQueue = fileQueue.concat([opts.input]);
                batchTotal += 1;
                return true;
            }
            root.notify(I18n.trFor("duxOcr", "A scan is already running"), "", true);
            return false;
        }
        saveEdits();
        const screenCapture = ["region", "window", "full", "all", "last"].indexOf(source) >= 0;
        _pending = {
            "source": source,
            "opts": opts
        };
        // The popout must not end up in the screenshot: close it and give it time to animate out.
        if (screenCapture && anyPopoutOpen()) {
            hideUi(true);
            captureDelayTimer.restart();
        } else {
            _launchPending();
        }
        return true;
    }

    Timer {
        id: captureDelayTimer
        interval: 320
        onTriggered: root._launchPending()
    }

    function _launchPending() {
        const p = _pending;
        if (!p)
            return;
        _pending = null;
        const source = p.source, opts = p.opts;
        const args = ["scan", "--format", "json", "--source", source === "file" ? "file" : source];
        if (opts.input)
            args.push(opts.input);
        args.push("--mode", opts.mode || outputMode);
        if (setting("detectColumns", false))
            args.push("--columns");
        args.push("--script", opts.script || scripts);
        args.push("--detection", setting("detection", "balanced"));
        args.push("--min-confidence", String(Number(setting("minConfidence", 50)) / 100));
        if (setting("rotate180", false))
            args.push("--rotate180");
        if (setting("grayscale", false))
            args.push("--grayscale");
        if (!setting("upscaleSmall", true))
            args.push("--no-upscale");
        if (opts.noHistory || !setting("historyEnabled", true)) {
            args.push("--no-history");
        } else {
            args.push("--history", String(setting("historyLimit", 30)));
            if (!setting("historyImages", true))
                args.push("--no-history-images");
        }
        if (source === "region" && (opts.noConfirm || setting("regionNoConfirm", false)))
            args.push("--no-confirm");
        const delay = Number(setting("captureDelay", 0));
        if ((source === "full" || source === "window" || source === "all") && delay > 0)
            args.push("--delay", String(delay));
        args.push("--threads", threadsArg(), "--idle", idleArg());

        lastError = "";
        phase = ["region", "window", "full", "all", "last"].indexOf(source) >= 0 ? "capture" : "ocr";
        scanProc.opts = opts;
        scanProc.source = source;
        scanProc.reset();
        scanProc.command = backendCmd(args);
        scanProc.running = true;
    }

    function cancelScan() {
        fileQueue = [];
        batchTotal = 0;
        batchDone = 0;
        if (scanProc.running)
            scanProc.signal(15);
    }

    Process {
        id: scanProc
        property var opts: ({})
        property string source: ""
        property string out: ""
        property string err: ""
        property bool outDone: false
        property bool exited: false
        property int code: -1

        function reset() {
            out = "";
            err = "";
            outDone = false;
            exited = false;
            code = -1;
        }
        function maybeFinish() {
            if (exited && outDone)
                root._onScanDone(source, opts, code, out, err);
        }

        stdout: StdioCollector {
            onStreamFinished: {
                scanProc.out = text;
                scanProc.outDone = true;
                scanProc.maybeFinish();
            }
        }
        // stderr carries progress markers ("##PHASE ocr") and diagnostics
        stderr: SplitParser {
            onRead: line => {
                if (line.startsWith("##PHASE ")) {
                    root.phase = line.substring(8).trim();
                    return;
                }
                scanProc.err = (scanProc.err + "\n" + line).slice(-4000);
            }
        }
        onExited: (exitCode, exitStatus) => {
            code = exitCode;
            exited = true;
            maybeFinish();
        }
    }

    function _onScanDone(source, opts, code, out, err) {
        phase = "";
        let res = null;
        const line = (out || "").trim().split("\n").filter(l => l.startsWith("{")).pop();
        try {
            res = line ? JSON.parse(line) : null;
        } catch (e) {
            res = null;
        }

        if (!res) {
            const msg = (err || "").trim().split("\n").pop() || I18n.trFor("duxOcr", "backend exited with code %1").arg(code);
            lastError = msg;
            if (code === 15 || code === -1 || code === 143)
                lastError = "";
            else
                notify(I18n.trFor("duxOcr", "OCR failed"), msg, true);
            if (code === 127 || code === 126)
                refreshStatus();
            _next(false);
            return;
        }
        if (!res.ok) {
            if (res.code === "cancelled") {
                lastError = "";
                if (opts.reopen)
                    showUi();
                _next(false);
                return;
            }
            lastError = res.error || I18n.trFor("duxOcr", "Unknown error");
            if (res.code === "not_installed")
                refreshStatus();
            notify(I18n.trFor("duxOcr", "OCR failed"), lastError, true);
            if (opts.reopen || !opts.shortcut)
                showUi();
            _next(false);
            return;
        }

        if (opts.batch) {
            batchDone += 1;
            const header = "── " + (opts.input || "").split("/").pop() + " ──";
            batchText = batchText + (batchText ? "\n\n" : "") + header + "\n" + (res.text || "");
            res.text = batchText;
        }
        result = res;
        resultText = res.text || "";
        revision += 1;
        if (setting("historyEnabled", true))
            refreshHistory();

        const hasText = (res.text || "").length > 0;
        const lines = res.line_count || 0;
        const more = fileQueue.length > 0;
        if (!more) {
            if (hasText && (autoCopy || opts.forceCopy) && !opts.noCopy) {
                copyText(resultText, true);
                notify(I18n.trFor("duxOcr", "Text copied"), lines === 1 ? I18n.trFor("duxOcr", "1 line recognised") : I18n.trFor("duxOcr", "%1 lines recognised").arg(lines), false);
            } else if (hasText) {
                notify(I18n.trFor("duxOcr", "Scan complete"), lines === 1 ? I18n.trFor("duxOcr", "1 line recognised") : I18n.trFor("duxOcr", "%1 lines recognised").arg(lines), false);
            } else {
                notify(I18n.trFor("duxOcr", "No text found"), "", false);
            }
            if (!opts.noPopout && (opts.reopen || (opts.shortcut && openPopoutAfterShortcut) || (!opts.shortcut && !anyPopoutOpen() && opts.showPopout)))
                showUi();
        }
        scanFinished(true);
        _next(true);
    }

    function _next(ok) {
        if (fileQueue.length === 0) {
            batchTotal = 0;
            batchDone = 0;
            return;
        }
        const nextFile = fileQueue[0];
        fileQueue = fileQueue.slice(1);
        Qt.callLater(() => root.scan("file", {
                "input": nextFile,
                "batch": true,
                "showPopout": true
            }));
    }

    // Several files (drag & drop, multi-select): OCR them one after another and
    // concatenate the results under file-name headers.
    function scanFiles(paths, opts) {
        paths = (paths || []).filter(p => !!p);
        if (paths.length === 0)
            return;
        if (paths.length === 1) {
            scan("file", Object.assign({
                "input": paths[0]
            }, opts || {}));
            return;
        }
        batchText = "";
        batchDone = 0;
        batchTotal = paths.length;
        fileQueue = paths.slice(1);
        scan("file", Object.assign({
            "input": paths[0],
            "batch": true
        }, opts || {}));
    }

    // Re-run OCR on the current image with different options (layout mode, script)
    function reprocess(overrides) {
        if (!result || !result.image || busy)
            return;
        scan("file", Object.assign({
            "input": result.image,
            "noHistory": true,
            "noCopy": true
        }, overrides || {}));
    }

    function clearResult() {
        saveEdits();
        result = null;
        resultText = "";
        lastError = "";
        revision += 1;
    }

    // -------------------------------------------------------- history
    function refreshHistory() {
        if (!installed && statusKnown)
            return;
        Proc.runCommand("duxOcr.history", backendCmd(["history", "list", "--limit", String(setting("historyLimit", 30))]), (stdout, code) => {
            if (code !== 0)
                return;
            try {
                historyEntries = JSON.parse(stdout.trim() || "[]");
            } catch (e) {
                historyEntries = [];
            }
        }, 0, 15000, root);
    }

    function openHistory(id) {
        saveEdits();
        Proc.runCommand("duxOcr.historyGet", backendCmd(["history", "get", id]), (stdout, code) => {
            if (code !== 0)
                return;
            try {
                const e = JSON.parse(stdout.trim());
                if (!e.ok)
                    return;
                e.history_id = e.id;
                result = e;
                resultText = e.text || "";
                revision += 1;
            } catch (err) {}
        }, 0, 15000, root);
    }

    function deleteHistory(id) {
        Proc.runCommand("duxOcr.historyDel." + id, backendCmd(["history", "delete", id]), (stdout, code) => {
            if (result && result.history_id === id)
                result = Object.assign({}, result, {
                    "history_id": ""
                });
            refreshHistory();
        }, 0, 15000, root);
    }

    function clearHistory() {
        Proc.runCommand("duxOcr.historyClear", backendCmd(["history", "clear"]), (stdout, code) => {
            historyEntries = [];
            root.notify(I18n.trFor("duxOcr", "History cleared"), "", false);
        }, 0, 15000, root);
    }

    // Persist text the user edited in the popout back into the history entry
    function saveEdits() {
        if (!result || !result.history_id || resultText === (result.text || ""))
            return;
        if (result.text && batchTotal > 0)
            return;
        editProc.payload = resultText;
        editProc.command = backendCmd(["history", "update", result.history_id]);
        result = Object.assign({}, result, {
            "text": resultText
        });
        editProc.running = true;
    }

    Process {
        id: editProc
        property string payload: ""
        stdinEnabled: true
        onStarted: {
            write(payload);
            stdinEnabled = false;
        }
        onExited: {
            stdinEnabled = true;
            root.refreshHistory();
        }
    }

    // --------------------------------------------------------- status
    function refreshStatus() {
        Proc.runCommand("duxOcr.status", backendCmd(["status", "--compact"]), (stdout, code) => {
            let st = null;
            try {
                st = code === 0 ? JSON.parse(stdout.trim()) : null;
            } catch (e) {
                st = null;
            }
            backendStatus = st || {
                "ok": false,
                "venv": false
            };
            statusKnown = true;
            if (installed && historyEntries.length === 0)
                refreshHistory();
        }, 0, 20000, root);
    }

    function stopServer() {
        Proc.runCommand("duxOcr.stop", backendCmd(["stop"]), () => refreshStatus(), 0, 10000, root);
    }

    function warmup() {
        Proc.runCommand("duxOcr.warmup", backendCmd(["warmup", "--threads", threadsArg(), "--idle", idleArg()]), () => refreshStatus(), 0, 60000, root);
    }

    // -------------------------------------------------------- install
    // args e.g. [] | ["--packs-only", "cyrillic"] | ["--force"] | ["--uninstall"]
    function runInstall(args) {
        if (installProc.running)
            return;
        installLog = [];
        installError = "";
        installProgress = 0;
        installMessage = I18n.trFor("duxOcr", "Starting…");
        installProc.command = ["bash", installScript].concat(args || []);
        installProc.running = true;
    }

    function cancelInstall() {
        if (installProc.running)
            installProc.signal(15);
    }

    Process {
        id: installProc
        stdout: SplitParser {
            onRead: line => {
                if (line.startsWith("##STEP ")) {
                    const rest = line.substring(7);
                    const sp = rest.indexOf(" ");
                    root.installProgress = parseInt(sp > 0 ? rest.substring(0, sp) : rest) || root.installProgress;
                    root.installMessage = sp > 0 ? rest.substring(sp + 1) : "";
                } else if (line.startsWith("##ERROR ")) {
                    root.installError = line.substring(8);
                } else if (line !== "##DONE") {
                    root.installLog = root.installLog.concat([line]).slice(-200);
                }
            }
        }
        stderr: SplitParser {
            onRead: line => root.installLog = root.installLog.concat([line]).slice(-200)
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode === 0) {
                root.installMessage = I18n.trFor("duxOcr", "Done");
                ToastService.showInfo(I18n.trFor("duxOcr", "Dux OCR backend is ready"));
            } else {
                if (!root.installError)
                    root.installError = I18n.trFor("duxOcr", "Installer exited with code %1").arg(exitCode);
                ToastService.showError(I18n.trFor("duxOcr", "Dux OCR setup failed"), root.installError);
            }
            root.refreshStatus();
        }
    }

    // ------------------------------------------------------------ IPC
    IpcHandler {
        target: "duxOcr"

        function region(): string {
            return root.scan("region", {
                "shortcut": true
            }) ? "started" : "busy";
        }
        // Drag a box, release: the text is read and copied. Never opens the popout.
        function snip(): string {
            return root.scan("region", {
                "shortcut": true,
                "noConfirm": true,
                "forceCopy": true,
                "noPopout": true
            }) ? "started" : "busy";
        }
        function window(): string {
            return root.scan("window", {
                "shortcut": true
            }) ? "started" : "busy";
        }
        function screen(): string {
            return root.scan("full", {
                "shortcut": true
            }) ? "started" : "busy";
        }
        function last(): string {
            return root.scan("last", {
                "shortcut": true
            }) ? "started" : "busy";
        }
        function clipboard(): string {
            return root.scan("clipboard", {
                "shortcut": true
            }) ? "started" : "busy";
        }
        function file(path: string): string {
            return root.scan("file", {
                "input": path,
                "shortcut": true
            }) ? "started" : "busy";
        }
        function toggle(): string {
            if (!root.useOverlay && !root.preferredWidget())
                return "no bar widget (use the overlay display mode)";
            root.toggleUi();
            return "ok";
        }
        // Open/close the centred overlay, whatever the display mode setting says
        function overlay(): string {
            root.closePopoutsRequested();
            root.overlayModal.toggle();
            return "ok";
        }
        function history(): string {
            root.showHistory();
            return "ok";
        }
        function copyLast(): string {
            if (!root.resultText)
                return "empty";
            root.copyText(root.resultText, false);
            return "copied";
        }
        function lastText(): string {
            return root.resultText;
        }
        function status(): string {
            return JSON.stringify({
                "installed": root.installed,
                "busy": root.busy,
                "phase": root.phase,
                "open": root.anyPopoutOpen(),
                "lines": root.result ? root.result.line_count : 0,
                "server": root.backendStatus?.server ?? null
            });
        }
    }

    Component.onCompleted: {
        textView = setting("textView", "text");
        showBoxes = setting("showBoxes", true);
        refreshStatus();
        if (setting("preloadOnStartup", false))
            preloadTimer.start();
    }

    Timer {
        id: preloadTimer
        interval: 8000
        onTriggered: if (root.installed)
            root.warmup()
    }

    // ------------------------------------------------------- overlay
    // Centred overlay (display mode "overlay"). Closes on the X button, Escape, a click
    // outside it (which includes the bar icon) and, on niri, when another window takes
    // the keyboard (Alt+Tab). Everything it shows lives in this service, so closing it
    // keeps the scan and your edits.
    DModal {
        id: overlay
        layerNamespace: "dms:plugin:duxOcr"
        positioning: "center"
        modalWidth: Math.min(root.panelSize.w, screenWidth - Theme.spacingXL * 2)
        modalHeight: Math.min(root.panelSize.h, screenHeight - Theme.spacingXL * 2)
        backgroundColor: Theme.readableSurface      // same surface as the bar popouts
        showBackground: root.setting("overlayDim", true)
        closeOnEscapeKey: true
        closeOnBackgroundClick: true
        keepContentLoaded: true
        customKeyboardFocus: CompositorService.isNiri && root.setting("overlayCloseOnFocusLoss", true) ? WlrKeyboardFocus.OnDemand : null
        onBackgroundClicked: close()
        onOpened: Qt.callLater(() => {
            if (overlay.contentLoader && overlay.contentLoader.item)
                overlay.contentLoader.item.forceActiveFocus();
        })

        content: Component {
            FocusScope {
                id: overlayRoot
                focus: true

                // Close when the keyboard moves to another window (Alt+Tab, clicking a window).
                property bool hadFocus: false
                readonly property bool windowActive: Window.active
                onWindowActiveChanged: {
                    if (windowActive) {
                        hadFocus = true;
                        focusLossTimer.stop();
                    } else if (hadFocus) {
                        focusLossTimer.restart();
                    }
                }
                // Wait a moment: a dropdown menu takes the keyboard briefly while it is open.
                Timer {
                    id: focusLossTimer
                    interval: 200
                    onTriggered: {
                        if (!overlayRoot.windowActive && overlay.shouldBeVisible && root.setting("overlayCloseOnFocusLoss", true) && !overlay.transientSurfaceTracker.active && !fileBrowser.visible && !saveBrowser.visible)
                            overlay.close();
                    }
                }
                Connections {
                    target: overlay
                    function onDialogClosed() {
                        overlayRoot.hadFocus = false;
                    }
                }

                OcrPanel {
                    anchors.fill: parent
                    anchors.margins: Theme.spacingL
                    svc: root
                    inOverlay: true
                    transientSurfaceTracker: overlay.transientSurfaceTracker
                    focus: true
                    onCloseRequested: overlay.close()
                }
            }
        }
    }

    // ----------------------------------------------------- file dialogs
    FileBrowserModal {
        id: fileBrowser
        browserTitle: I18n.trFor("duxOcr", "Select images to scan")
        browserIcon: "image"
        multiple: true
        fileExtensions: ["*.png", "*.jpg", "*.jpeg", "*.webp", "*.bmp", "*.gif", "*.tif", "*.tiff", "*.avif", "*.svg", "*.ppm"]
        onAccepted: paths => {
            if (paths && paths.length)
                root.scanFiles(paths.map(p => p.startsWith("file://") ? decodeURIComponent(p.substring(7)) : p), {
                    "reopen": true
                });
        }
        onDialogClosed: Qt.callLater(() => root.showUi())
    }

    FileBrowserModal {
        id: saveBrowser
        browserTitle: I18n.trFor("duxOcr", "Save recognised text")
        browserIcon: "save"
        saveMode: true
        defaultFileName: "ocr-" + Qt.formatDateTime(new Date(), "yyyyMMdd-hhmmss") + ".txt"
        fileExtensions: ["*.txt", "*.md"]
        onFileSelected: filePath => {
            const p = filePath.startsWith("file://") ? decodeURIComponent(filePath.substring(7)) : filePath;
            Proc.runCommand("duxOcr.save", ["sh", "-c", "printf '%s\\n' \"$1\" > \"$2\"", "sh", root.resultText, p], (out, code) => {
                if (code === 0)
                    ToastService.showInfo(I18n.trFor("duxOcr", "Saved to %1").arg(p));
                else
                    ToastService.showError(I18n.trFor("duxOcr", "Could not save the file"), p);
            }, 0);
        }
        onDialogClosed: Qt.callLater(() => root.showUi())
    }
}
