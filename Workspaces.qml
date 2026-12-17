import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "omarchy.workspaces"

  function workspaceById(id) {
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      if (values[i].id === id) return values[i]
    }

    return null
  }

  // How workspace ids map onto monitors, set with "mode" on this widget's entry
  // in ~/.config/omarchy/shell.json:
  //   "blocks" - each monitor owns its own block of workspacesPerMonitor ids
  //              (1-10, 11-20, ...), as ~/.config/hypr/workspaces.lua sets up.
  //              This bar's block is derived from the workspace its monitor is
  //              showing, and cells are labelled by slot within the block.
  //   "shared" - every monitor draws from the same 1..workspacesPerMonitor ids,
  //              as stock Omarchy does. This bar lists the ones on its own
  //              monitor under their real numbers.
  readonly property bool sharedMode: String(setting("mode", "blocks")) === "shared"
  readonly property int workspacesPerMonitor: Math.max(1, Number(setting("workspacesPerMonitor", 10)))
  readonly property int placeholderCount: Math.min(5, workspacesPerMonitor)
  readonly property real activeFillAlpha: Math.max(0, Math.min(1, Number(setting("activeFillAlpha", 0.11))))

  // The bar window isn't attached yet when bindings first evaluate, so resolve
  // this widget's screen name once it is, the same way Bar.qml does.
  property string screenName: ""
  function resolveScreen() {
    var window = root.QsWindow ? root.QsWindow.window : null
    var name = window && window.screen ? String(window.screen.name || "") : ""
    if (name !== "") root.screenName = name
  }
  Timer {
    interval: 250
    repeat: true
    triggeredOnStart: true
    running: root.screenName === ""
    onTriggered: root.resolveScreen()
  }

  readonly property var monitor: {
    var values = Hyprland.monitors.values
    for (var i = 0; i < values.length; i++) {
      if (values[i].name === root.screenName) return values[i]
    }
    return null
  }
  // Connector -> block, from the file Omarchy's monitor-workspaces.lua keeps
  // them in, the same one the stock workspaces widget reads. Guessing the block
  // from the workspace a monitor shows goes wrong whenever that workspace is
  // visiting from another block, or Quickshell's activeWorkspace is stale.
  property var blocks: ({})

  function readBlocks(text) {
    var next = {}
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var fields = lines[i].split("\t")
      if (fields.length >= 3 && fields[1] !== "") next[fields[1]] = parseInt(fields[0], 10)
    }
    root.blocks = next
  }

  FileView {
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy/monitor-workspaces"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.readBlocks(text())
    onLoadFailed: root.readBlocks("")
  }

  function blockOf(id) {
    return Math.floor((id - 1) / workspacesPerMonitor)
  }

  // Until Hyprland has written the file, the workspace a monitor shows is in
  // its own block.
  readonly property int block: {
    if (sharedMode) return 0
    var known = root.blocks[root.screenName]
    if (known !== undefined) return known
    var active = monitor && monitor.activeWorkspace ? monitor.activeWorkspace.id : 1
    return blockOf(Math.max(active, 1))
  }
  readonly property int rangeMin: block * workspacesPerMonitor + 1

  // A workspace from another block that sits on this monitor.
  function isGuest(id) {
    return !root.sharedMode && root.blockOf(id) !== root.block
  }

  // Until the bar's monitor resolves, treat every workspace as this bar's.
  function onThisMonitor(workspace) {
    return !root.monitor || !workspace.monitor || workspace.monitor.name === root.monitor.name
  }

  function workspaceIds() {
    var ids = []
    for (var n = 0; n < root.placeholderCount; n++) {
      var placeholder = root.workspaceById(root.rangeMin + n)
      // A shared id already open on another monitor belongs to that monitor's bar.
      if (root.sharedMode && placeholder && !root.onThisMonitor(placeholder)) continue
      ids.push(root.rangeMin + n)
    }
    var values = Hyprland.workspaces.values

    for (var i = 0; i < values.length; i++) {
      var id = values[i].id
      if (id < root.rangeMin || id >= root.rangeMin + root.workspacesPerMonitor || ids.indexOf(id) !== -1) continue
      if (root.sharedMode && !root.onThisMonitor(values[i])) continue
      ids.push(id)
    }

    // Minimizing a workspace's last window empties it, and Hyprland drops an
    // empty workspace, but its cell stays to hold the minimized window's icon.
    var toplevels = Hyprland.toplevels.values
    for (var t = 0; t < toplevels.length; t++) {
      if (!root.isMinimized(toplevels[t])) continue
      var from = root.minimizedOrigin(toplevels[t])
      if (from < root.rangeMin || from >= root.rangeMin + root.workspacesPerMonitor || ids.indexOf(from) !== -1) continue
      var open = root.workspaceById(from)
      if (root.sharedMode && open && !root.onThisMonitor(open)) continue
      ids.push(from)
    }

    ids.sort(function(left, right) { return left - right })

    // After the monitor's own come workspaces from other blocks that are on
    // this monitor, as the stock widget lists them.
    var guests = []
    if (!root.sharedMode && root.monitor) {
      for (var j = 0; j < values.length; j++) {
        var guest = values[j]
        if (guest.id > 0 && root.isGuest(guest.id) && guest.monitor && guest.monitor.name === root.monitor.name)
          guests.push(guest.id)
      }
      guests.sort(function(left, right) { return left - right })
    }
    return ids.concat(guests)
  }

  function focusWorkspaceCommand(id) {
    // A shared workspace that moved to another monitor since this bar last drew
    // is switched to where it is rather than pulled onto this monitor.
    var workspace = root.workspaceById(id)
    if (root.sharedMode && workspace && !root.onThisMonitor(workspace))
      return "hyprctl dispatch " + Util.shellQuote("hl.dsp.focus({ workspace = \"" + id + "\" })")
    // Focus this bar's monitor first so a not-yet-created workspace opens here.
    var focusMonitor = root.monitor
      ? "hyprctl dispatch " + Util.shellQuote("hl.dsp.focus({ monitor = \"" + root.monitor.name + "\" })") + " && "
      : ""
    return focusMonitor + "hyprctl dispatch " + Util.shellQuote("hl.dsp.focus({ workspace = \"" + id + "\", on_current_monitor = true })")
  }

  function focusWorkspace(id) {
    if (!root.bar) return
    root.bar.run(root.focusWorkspaceCommand(id))
  }

  // Clicking an icon normally only focuses its workspace: the window it stands
  // for is already on screen in the tiling layout, so there's nothing more to
  // reveal. While one window on that workspace is maximized (the outlined
  // state) the rest sit hidden behind it, and the icon is the only handle on
  // them - so focus that window instead, which brings it to the front.
  //
  // Focusing it warps the pointer to its centre, which would yank the
  // cursor off the bar the click came from. `cursor:no_warps` is what suppresses
  // that, so flip it around the dispatch and put it back - the same thing
  // ~/.config/hypr/workspaces.lua does around its own scripted focus. It takes a
  // Lua `eval` rather than `keyword`, which a Lua config has no parser for.
  function focusWindowCommand(toplevel) {
    if (!toplevel || !toplevel.address) return ""
    var address = "address:0x" + String(toplevel.address).toLowerCase()
    var lua = 'local warps = hl.get_config("cursor.no_warps")'
      + ' hl.config({ cursor = { no_warps = true } })'
      + ' hl.dispatch(hl.dsp.focus({ window = "' + address + '" }))'
      + ' hl.config({ cursor = { no_warps = warps } })'
    return "hyprctl eval " + Util.shellQuote(lua)
  }

  function focusWindow(toplevel) {
    var command = root.focusWindowCommand(toplevel)
    if (root.bar && command) root.bar.run(command)
  }

  // A scrolling workspace is the other case where the icon's window can be out
  // of sight: it may sit in a column scrolled off screen. Focusing the window
  // scrolls it into view (scrolling:follow_focus) and switches to its
  // workspace in the same step. A workspace's layout can change at runtime, so
  // ask Hyprland at click time instead of tracking it.
  function revealWindow(toplevel, id) {
    var focusWindow = root.focusWindowCommand(toplevel)
    if (!root.bar || !focusWindow) return root.focusWorkspace(id)
    var layout = "hyprctl -j workspaces | jq -r " + Util.shellQuote(".[] | select(.id == " + Number(id) + ") | .tiledLayout")
    root.bar.run('if [ "$(' + layout + ')" = scrolling ]; then ' + focusWindow + "; else " + root.focusWorkspaceCommand(id) + "; fi")
  }

  // Windows minimized to the dock (omarchy-hyprland-window-minimize) wait on
  // special:minimized, tagged with the workspace they left. They keep a dimmed
  // icon on that workspace, and clicking it brings the window back there.
  readonly property string minimizedWorkspace: "special:minimized"

  function minimizedFromTag(client) {
    var tags = client.tags || []
    for (var i = 0; i < tags.length; i++) {
      var match = /^omarchy-minimized-from-(\d+)\*?$/.exec(String(tags[i]))
      if (match) return parseInt(match[1], 10)
    }
    return 0
  }

  // Whether a window is minimized comes from Quickshell's own toplevel, which
  // moves the moment Hyprland moves the window: the clients snapshot lands a
  // beat later, and going by it left the icon gone in between, so it flashed
  // out and back in.
  function isMinimized(toplevel) {
    return !!toplevel && !!toplevel.workspace && toplevel.workspace.name === root.minimizedWorkspace
  }

  // The workspace a minimized window left: its tag, or until the snapshot that
  // carries the tag arrives, the workspace the last snapshot still has it on.
  function minimizedOrigin(toplevel) {
    var address = String(toplevel.address || "").toLowerCase()
    var from = root.minimizedFrom[address]
    if (from) return from
    var client = root.clients[address]
    return client && client.workspace && client.workspace.id > 0 ? client.workspace.id : 0
  }

  function minimizedToplevels(id) {
    var list = []
    var values = Hyprland.toplevels.values
    for (var i = 0; i < values.length; i++) {
      if (root.isMinimized(values[i]) && root.minimizedOrigin(values[i]) === id) list.push(values[i])
    }
    return list
  }

  // The same steps the dock takes, plus dropping the tag the minimize left, so
  // the window lands back on its own workspace, focused, without the pointer
  // warping off the bar.
  function restoreWindow(toplevel, id) {
    if (!root.bar || !toplevel || !toplevel.address) return
    var target = 'window = "address:0x' + String(toplevel.address).toLowerCase() + '"'
    // A workspace that closed when it emptied reopens on this bar's monitor.
    var focusMonitor = !root.workspaceById(id) && root.monitor
      ? ' hl.dispatch(hl.dsp.focus({ monitor = "' + root.monitor.name + '" }))'
      : ""
    var lua = 'local warps = hl.get_config("cursor.no_warps")'
      + ' hl.config({ cursor = { no_warps = true } })'
      + focusMonitor
      + ' hl.dispatch(hl.dsp.window.tag({ tag = "-omarchy-minimized-from-' + Number(id) + '", ' + target + ' }))'
      + ' hl.dispatch(hl.dsp.window.move({ workspace = "' + Number(id) + '", follow = false, ' + target + ' }))'
      + ' hl.dispatch(hl.dsp.focus({ ' + target + ' }))'
      + ' hl.config({ cursor = { no_warps = warps } })'
    root.bar.run("hyprctl eval " + Util.shellQuote(lua))
  }

  // What omarchy-hyprland-window-minimize does, except that it only refocuses
  // the window's workspace when the window had focus: minimizing one on another
  // workspace from here shouldn't switch to that workspace.
  function minimizeWindow(toplevel, id) {
    root.close()
    if (!root.bar || !toplevel || !toplevel.address || !(id > 0)) return
    var address = "0x" + String(toplevel.address).toLowerCase()
    var target = 'window = "address:' + address + '"'
    var lua = 'local active = hl.get_active_window()'
      + ' local focused = active and string.lower(active.address) == "' + address + '"'
      + ' for _, w in ipairs(hl.get_windows()) do'
      + '   if string.lower(w.address) == "' + address + '" then'
      + '     for _, tag in ipairs(w.tags or {}) do'
      + '       local name = tag:gsub("%*$", "")'
      + '       if name:match("^omarchy%-minimized%-from%-%d+$") then hl.dispatch(hl.dsp.window.tag({ tag = "-" .. name, ' + target + ' })) end'
      + '     end'
      + '   end'
      + ' end'
      + ' hl.dispatch(hl.dsp.window.tag({ tag = "+omarchy-minimized-from-' + Number(id) + '", ' + target + ' }))'
      + ' hl.dispatch(hl.dsp.window.move({ workspace = "' + root.minimizedWorkspace + '", follow = false, ' + target + ' }))'
      + ' if focused then hl.dispatch(hl.dsp.focus({ workspace = "' + Number(id) + '" })) end'
    root.bar.run("hyprctl eval " + Util.shellQuote(lua))
  }

  // Right-clicking an icon opens a small menu for the window it stands for.
  // PopupCard hands itself to the bar's popout coordinator with this widget as
  // owner, which calls close() when another popup takes over.
  property var menuToplevel: null
  property Item menuAnchor: null
  property bool windowMenuOpen: false
  readonly property string menuWindowTitle: root.menuToplevel ? String(root.menuToplevel.title || "") : ""
  // The launcher entry behind the icon, for "New window". An agent's entry is a
  // guess from its terminal, so it gets none rather than the wrong app.
  property var menuEntry: null
  // The workspace whose cell the icon sits in: a minimized window's origin.
  property int menuWorkspaceId: 0
  readonly property bool menuWindowMinimized: root.isMinimized(root.menuToplevel)

  function close() { root.windowMenuOpen = false }

  function openWindowMenu(toplevel, anchor, workspaceId) {
    if (root.bar) root.bar.hideTooltip(anchor)
    root.menuToplevel = toplevel
    root.menuWorkspaceId = workspaceId || 0
    root.menuEntry = (anchor && !anchor.isAgentWindow && anchor.desktopEntry) || null
    root.menuAnchor = anchor
    root.windowMenuOpen = true
  }

  // Launched the way the app launcher does, so the window lands in an app scope
  // rather than the bar's.
  function launchEntry(entry) {
    root.close()
    if (!root.bar || !entry || !entry.id) return
    root.bar.run("uwsm-app -- gtk-launch " + Util.shellQuote(String(entry.id) + ".desktop"))
  }

  function closeWindow(toplevel) {
    root.close()
    if (!root.bar || !toplevel || !toplevel.address) return
    var address = "address:0x" + String(toplevel.address).toLowerCase()
    root.bar.run("hyprctl dispatch " + Util.shellQuote('hl.dsp.window.close({ window = "' + address + '" })'))
  }

  // Window detail (pid, geometry, class) comes from this widget's own
  // `hyprctl -j clients` snapshot, never Hyprland.refreshToplevels(). Quickshell's
  // refresh only ever adds toplevels: when a window closes while that request is
  // in flight, the reply re-creates it after its closewindow event has already
  // removed it, and nothing removes it again. Asking for detail the moment each
  // window opened is exactly when short-lived windows close, so the bar collected
  // ghost icons. The snapshot is also the record of which windows really exist,
  // so ghosts left behind by anything else stay hidden too.
  property var clients: ({})
  // Where each window sits for ordering purposes, by address. A maximized
  // window reports its monitor's origin instead of its tile, so every window
  // maximized on a workspace claims the same spot and the icon row reshuffles
  // on nothing - the tiling layout underneath never moved. Keep the last
  // position each window had while tiled and order by that instead. Rebuilt
  // from each snapshot, so closed windows drop out.
  property var tiledPositions: ({})
  // Address -> the workspace id a minimized window was minimized from.
  property var minimizedFrom: ({})
  property bool clientsLoaded: false
  property string clientsSignature: ""
  property bool clientsRefetch: false

  // Events that can add, remove, move or re-tile a window. Focus changes are in
  // because a swap or resize emits nothing of its own, but is usually followed by one.
  readonly property var clientEvents: ["openwindow", "closewindow", "movewindowv2", "changefloatingmode", "fullscreen", "activewindowv2", "configreloaded", "togglegroup", "moveintogroup", "moveoutofgroup", "windowtitlev2"]

  function fetchClients() {
    if (clientsProc.running) {
      root.clientsRefetch = true
      return
    }
    clientsProc.running = true
  }

  function applyClients(text) {
    var list
    try { list = JSON.parse(String(text || "")) } catch (e) { return }
    if (!Array.isArray(list)) return

    var map = {}
    var positions = {}
    var minimized = {}
    var signature = []
    for (var i = 0; i < list.length; i++) {
      var client = list[i]
      // Quickshell's toplevel.address is bare lowercase hex; hyprctl prefixes 0x.
      var address = String(client.address || "").replace(/^0x/, "").toLowerCase()
      if (address === "") continue
      map[address] = client
      var at = (client.at && client.at.length === 2) ? client.at : [0, 0]
      var remembered = root.tiledPositions[address]
      // A minimized window is laid out again on the hidden workspace, so it
      // keeps the spot it had on its own workspace, and its icon its place.
      var parked = !!client.workspace && client.workspace.name === root.minimizedWorkspace
      positions[address] = ((client.fullscreen > 0 || parked) && remembered) ? remembered : at
      var from = parked ? root.minimizedFromTag(client) : 0
      if (from > 0) minimized[address] = from
      signature.push([address, client.pid, client.class, positions[address], client.workspace ? (client.workspace.id || client.workspace.name) : "", client.fullscreen,
        (client.grouped || []).join(","), client.visible, from].join(":"))
    }
    root.tiledPositions = positions
    // The window the menu was opened for has gone, taking its icon with it.
    if (root.windowMenuOpen && !map[String(root.menuToplevel && root.menuToplevel.address || "").toLowerCase()]) root.close()

    root.clientsLoaded = true
    // Every new model array rebuilds the icon row, so only publish a snapshot
    // that changed something the row reads.
    var joined = signature.sort().join("|")
    if (joined === root.clientsSignature) return
    root.clientsSignature = joined
    root.clients = map
    root.minimizedFrom = minimized
  }

  function clientFor(toplevel) {
    if (!toplevel || !toplevel.address) return null
    return root.clients[String(toplevel.address).toLowerCase()] || null
  }

  // A group stacks its windows in one tile and shows one at a time, so like a
  // maximized workspace the icon is the only handle on the hidden ones.
  function inGroup(toplevel) {
    var client = root.clientFor(toplevel)
    return client !== null && (client.grouped || []).length > 1
  }

  // Hyprland reports `visible: false` only for a group member behind another
  // tab - windows on a workspace that isn't shown still report true.
  function behindGroupTab(toplevel) {
    var client = root.clientFor(toplevel)
    return root.inGroup(toplevel) && client.visible === false
  }

  // Grouped windows share their tile's position, so order them by tab.
  function groupIndex(toplevel) {
    var client = root.clientFor(toplevel)
    if (!client || !client.grouped) return 0
    return Math.max(0, client.grouped.indexOf("0x" + String(toplevel.address).toLowerCase()))
  }

  // Hyprland's fullscreen modes: 0 none, 1 maximized (SUPER+ALT+F "Full width"),
  // 2 fullscreen (SUPER+F). Only the maximized variant is flagged; true
  // fullscreen already hides the bar, so there'd be nothing to see.
  readonly property int maximizedMode: 1

  function workspaceMaximized(id) {
    for (var address in root.clients) {
      var client = root.clients[address]
      if (client.workspace && client.workspace.id === id && client.fullscreen === root.maximizedMode) return true
    }
    return false
  }

  Process {
    id: clientsProc
    command: ["hyprctl", "-j", "clients"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyClients(text)
    }
    // An event that landed mid-request may describe a window this reply predates.
    onExited: {
      if (!root.clientsRefetch) return
      root.clientsRefetch = false
      clientsDebounce.restart()
    }
  }

  Timer {
    id: clientsDebounce
    interval: 50
    onTriggered: root.fetchClients()
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (event && root.clientEvents.indexOf(String(event.name)) !== -1) clientsDebounce.restart()
    }
  }

  Component.onCompleted: root.fetchClients()

  // Hyprland hands a workspace's toplevels back in the order it happens to hold
  // them, which is creation order until a window is moved, swapped, or pulled in
  // from another workspace - after that the leftmost tile can be the last icon.
  // Sort by where each window actually sits instead, columns left to right and
  // top to bottom within a column, so the icon row reads in the same order as
  // the windows it stands for.
  function toplevelPosition(toplevel) {
    if (!toplevel || !toplevel.address) return [0, 0]
    var at = root.tiledPositions[String(toplevel.address).toLowerCase()]
    return (at && at.length === 2) ? at : [0, 0]
  }

  // Until the first snapshot lands every toplevel shows; after that, only the
  // ones Hyprland still reports.
  function orderedToplevels(list) {
    var sorted = (list || []).slice().filter(function(toplevel) {
      return !root.clientsLoaded || root.clientFor(toplevel) !== null
    })
    sorted.sort(function(left, right) {
      var a = root.toplevelPosition(left)
      var b = root.toplevelPosition(right)
      if (a[0] !== b[0]) return a[0] - b[0]
      if (a[1] !== b[1]) return a[1] - b[1]
      return root.groupIndex(left) - root.groupIndex(right)
    })
    return sorted
  }

  // Dot-separated class segments, lowercased (e.g. "md.Obsidian" -> ["md", "obsidian"]).
  function classSegments(value) {
    return String(value || "").toLowerCase().split(".").filter(function(s) { return s.length > 0 })
  }

  // True if `needle` appears as a contiguous, whole-segment run inside `haystack`.
  // Segment-based so "obs" doesn't match inside "md.obsidian.obsidian" the way a
  // raw substring check would (that's how OBS Studio's StartupWMClass, "obs",
  // used to get matched instead of Obsidian's).
  function segmentsContain(haystack, needle) {
    if (needle.length === 0 || needle.length > haystack.length) return false
    for (var start = 0; start <= haystack.length - needle.length; start++) {
      var match = true
      for (var j = 0; j < needle.length; j++) {
        if (haystack[start + j] !== needle[j]) { match = false; break }
      }
      if (match) return true
    }
    return false
  }

  // Omarchy webapps launch via `omarchy-launch-webapp <url>` (Chrome --app
  // mode), which has no StartupWMClass at all - Chrome instead generates a
  // class embedding the site's hostname (e.g. "chrome-discord.com__..." for
  // https://discord.com/...). Extract that hostname from the entry's Exec so
  // it can be matched against the live window class.
  function webappHostname(entry) {
    var exec = String(entry.execString || "")
    var execMatch = exec.match(/omarchy-launch-(?:or-focus-)?webapp\s+"?(https?:\/\/[^\s"]+)/)
    if (!execMatch) return ""
    var hostMatch = execMatch[1].match(/^https?:\/\/([^\/]+)/)
    if (!hostMatch) return ""
    // Chrome leaves the port out of the class it generates, so a self-hosted
    // app on http://host:8888/ still reports "brave-host__-Default".
    return hostMatch[1].replace(/:\d+$/, "").replace(/^www\./, "").toLowerCase()
  }

  // org.omarchy.agent is a fixed class every coding agent CLI shares (see
  // omarchy-agent), so there's no desktop entry to resolve an icon from.
  // Only Claude and Codex ship a dedicated mark in the agents bar panel's own
  // assets; any other/undetected agent falls back to Claude's, since it's
  // Omarchy's default.
  readonly property string agentIconsPath: "/usr/share/omarchy/shell/plugins/agents/assets/"
  readonly property var knownAgentBinaries: ["claude", "codex", "copilot", "crush", "grok", "omp", "pi"]

  function agentIconNameFor(binary) {
    return binary === "codex" ? "codex" : "claude"
  }

  // The RDP manager launches every FreeRDP session with its own /wm-class of
  // "omarchy-rdp-<connection-id>", so no two sessions share a class and none of
  // them matches a desktop entry or icon-theme name. They all get the one mark
  // shipped next to this file instead.
  readonly property string rdpIconSource: Qt.resolvedUrl("assets/rdp.svg")

  // A theme lookup (image://icon) hands back the file nearest the size asked
  // for, so an app that ships only PNGs gets a smaller one stretched up -
  // brave's 32px drawn into a 36px box comes out soft. Resolve each icon name
  // to its own file instead - an SVG, else the largest PNG - so the Image only
  // ever scales down. Names resolve once, in the background; until then (and
  // for names with no file) the theme lookup stands in.
  property var sharpIcons: ({})
  // Mutated in place, not reassigned, so asking from a binding notifies nothing.
  readonly property var sharpIconQueue: []

  function sharpIconSource(name, fallback) {
    name = String(name || "")
    if (name === "" || name.charAt(0) === "/") return fallback
    var path = root.sharpIcons[name]
    if (path === undefined) {
      if (root.sharpIconQueue.indexOf(name) === -1) {
        root.sharpIconQueue.push(name)
        Qt.callLater(root.resolveSharpIcons)
      }
      return fallback
    }
    return path !== "" ? Util.fileUrl(path) : fallback
  }

  function resolveSharpIcons() {
    if (sharpIconProc.running || root.sharpIconQueue.length === 0) return
    sharpIconProc.names = root.sharpIconQueue.splice(0)
    sharpIconProc.running = true
  }

  // Prints "name<TAB>path" per name (path empty when nothing matched), looking
  // through the current icon theme before hicolor, user dirs before system.
  readonly property string sharpIconScript:
    "theme=$(gsettings get org.gnome.desktop.interface icon-theme 2>/dev/null | tr -d \"'\"); "
    + "dirs=; for b in \"${XDG_DATA_HOME:-$HOME/.local/share}/icons\" \"$HOME/.icons\" /usr/share/icons; do "
    + "for t in $theme hicolor; do [ -d \"$b/$t\" ] && dirs=\"$dirs $b/$t\"; done; done; "
    + "for n; do best=; size=0; "
    + "for d in $dirs; do "
    + "best=$(find \"$d\" -path \"*/apps/$n.svg\" -print -quit 2>/dev/null); [ -n \"$best\" ] && break; "
    + "for f in $(find \"$d\" -path \"*/apps/$n.png\" 2>/dev/null); do "
    + "s=$(echo \"$f\" | sed -n 's|.*/\\([0-9]*\\)x[0-9]*\\(@[0-9]*x\\)\\?/.*|\\1|p'); "
    + "[ \"${s:-0}\" -gt \"$size\" ] && { size=$s; best=$f; }; done; "
    + "[ -n \"$best\" ] && break; done; "
    + "if [ -z \"$best\" ]; then for f in /usr/share/pixmaps/$n.svg /usr/share/pixmaps/$n.png; do "
    + "[ -f \"$f\" ] && { best=$f; break; }; done; fi; "
    + "printf '%s\\t%s\\n' \"$n\" \"$best\"; done"

  Process {
    id: sharpIconProc
    property var names: []
    command: ["bash", "-c", root.sharpIconScript, "sharp-icons"].concat(names)
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var next = Object.assign({}, root.sharpIcons)
        var lines = text.split("\n")
        for (var i = 0; i < lines.length; i++) {
          var tab = lines[i].indexOf("\t")
          if (tab > 0) next[lines[i].substr(0, tab)] = lines[i].substr(tab + 1)
        }
        // Names the script never got to still count as looked up.
        for (var j = 0; j < sharpIconProc.names.length; j++) {
          if (next[sharpIconProc.names[j]] === undefined) next[sharpIconProc.names[j]] = ""
        }
        root.sharpIcons = next
      }
    }
    onExited: Qt.callLater(root.resolveSharpIcons)
  }

  function isRdpClass(appId) {
    return /^omarchy-rdp(-|$)/.test(String(appId || ""))
  }

  // omarchy-launch-tui defaults an unlabeled command's class to
  // "org.omarchy.<binary>" (e.g. "org.omarchy.yazi" for `omarchy-launch-tui
  // yazi`) unless the caller passes its own --app-id, as omarchy-agent does.
  // That prefixed class never matches a real desktop entry or icon-theme
  // name, so strip it back to the bare binary name to look up instead.
  function tuiBinaryName(appId) {
    var match = /^org\.omarchy\.(.+)$/.exec(String(appId || ""))
    return match ? match[1] : ""
  }

  // Descend up to 5 levels of children from the window's PID looking for a
  // known agent binary (the window's own PID is usually the terminal
  // emulator's, with the agent CLI running as its child/grandchild), printing
  // "agent:<binary>" on a hit. Otherwise, for a plain terminal, print
  // "fg:<binary>" for the program in the foreground of its tty - the process
  // group the shell handed the terminal to - so any TUI can supply its icon.
  function windowProbeScript(pid, checkForeground) {
    var agentWalk = "frontier=" + pid + "; for d in 1 2 3 4 5; do "
      + "frontier=$(pgrep -P \"$frontier\" | tr '\\n' ',' | sed 's/,$//'); "
      + "[ -z \"$frontier\" ] && break; "
      + "for p in $(echo \"$frontier\" | tr ',' ' '); do "
      + "c=$(ps -o comm= -p \"$p\" 2>/dev/null); "
      + "case \"$c\" in " + root.knownAgentBinaries.join("|") + ") echo \"agent:$c\"; exit 0;; esac; "
      + "done; done"
    if (!checkForeground) return agentWalk
    // comm is capped at 15 characters, so names that long fall back to argv[0].
    return agentWalk + "; for p in $(pgrep -P " + pid + "); do "
      + "fg=$(ps -o tpgid= -p \"$p\" 2>/dev/null | tr -d ' '); "
      + "[ -n \"$fg\" ] && [ \"$fg\" -gt 0 ] || continue; "
      + "c=$(ps -o comm= -p \"$fg\" 2>/dev/null); "
      + "[ ${#c} -ge 15 ] && c=$(basename -- \"$(ps -o args= -p \"$fg\" | awk '{print $1}')\"); "
      + "[ -n \"$c\" ] && { echo \"fg:$c\"; exit 0; }; "
      + "done"
  }

  // A terminal is the one window whose class actively lies about what the user
  // is looking at: an agent CLI started from the shell keeps the emulator's own
  // class, so the cell shows a terminal for what is really a Claude session.
  // Probe these the same way org.omarchy.agent windows are probed, and let the
  // detected binary - not the class - pick the icon.
  readonly property var knownTerminalClasses: ["alacritty", "foot", "kitty", "ghostty", "wezterm"]

  // An idle terminal's foreground program is its shell, and some icon themes
  // ship a "bash" or "fish" icon that would otherwise replace the terminal's own.
  readonly property var knownShells: ["bash", "zsh", "fish", "sh", "dash", "nu", "ksh", "tcsh", "csh", "elvish", "xonsh"]

  function isTerminalClass(appId) {
    var segments = classSegments(appId)
    for (var i = 0; i < segments.length; i++) {
      if (root.knownTerminalClasses.indexOf(segments[i]) !== -1) return true
    }
    return false
  }

  // Match a running window back to the same desktop entry the app launcher
  // menu would show for it, so icons stay consistent with the launcher.
  function findDesktopEntry(appId) {
    if (!appId) return null

    var lower = appId.toLowerCase()
    var appSegments = classSegments(appId)
    var values = DesktopEntries.applications.values || []
    var i, entry, startupClass, hostname

    // 1. Exact StartupWMClass match.
    for (i = 0; i < values.length; i++) {
      startupClass = String(values[i].startupClass || "").toLowerCase()
      if (startupClass !== "" && startupClass === lower) return values[i]
    }

    // 2. StartupWMClass as a contiguous run of segments within the live app
    // id (e.g. Obsidian ships "md.Obsidian" but the live window reports
    // "md.obsidian.Obsidian").
    for (i = 0; i < values.length; i++) {
      startupClass = String(values[i].startupClass || "")
      if (startupClass === "") continue
      var startupSegments = classSegments(startupClass)
      if (segmentsContain(appSegments, startupSegments) || segmentsContain(startupSegments, appSegments))
        return values[i]
    }

    // 3. Omarchy webapp hostname match (Discord, WhatsApp, etc.).
    for (i = 0; i < values.length; i++) {
      hostname = webappHostname(values[i])
      if (hostname !== "" && lower.indexOf(hostname) !== -1) return values[i]
    }

    return DesktopEntries.byId(appId) || DesktopEntries.heuristicLookup(appId) || null
  }

  // Exact-only lookup for a program found inside a terminal. Binary names are
  // short and generic (git, less, top), so the segment, hostname and heuristic
  // passes above would too often hand them an unrelated app's icon.
  function findExactDesktopEntry(binary) {
    if (!binary) return null

    var lower = binary.toLowerCase()
    var values = DesktopEntries.applications.values || []
    for (var i = 0; i < values.length; i++) {
      if (String(values[i].startupClass || "").toLowerCase() === lower) return values[i]
    }
    return DesktopEntries.byId(binary) || null
  }

  // Icons don't agree on how much of their canvas the artwork covers: most run
  // edge to edge, but some (Orca, foot) leave a transparent margin of ~10% a
  // side, so at the same box size they draw visibly smaller than their
  // neighbours. Measure each icon's opaque bounds once and zoom it so the
  // artwork, not the canvas, covers iconFill of the box. Set "normalizeIcons":
  // false on this widget's entry in ~/.config/omarchy/shell.json to draw icons
  // as shipped.
  readonly property bool normalizeIcons: setting("normalizeIcons", true) !== false
  // How much of the box every icon's artwork covers once normalized, so a
  // full-bleed icon and a padded one end up the same size. Set "iconFill" on
  // this widget's entry to tune it (1 = edge to edge).
  readonly property real iconFill: Math.max(0.5, Math.min(1, Number(setting("iconFill", 0.85))))
  // Icon box as a share of the bar's height. Set "iconScale" on this widget's
  // entry to grow the icons without making the whole bar taller.
  readonly property real iconScale: Math.max(0.3, Math.min(0.9, Number(setting("iconScale", 0.58))))
  // Same for the workspace number, as a share of the body font.
  readonly property real numberScale: Math.max(0.5, Math.min(2, Number(setting("numberScale", 0.8))))
  // Caps the zoom, so a small glyph on a big empty canvas isn't blown up to mush.
  readonly property real maxIconZoom: 1.5
  // Soft drop shadows are faint; only pixels at least this opaque count as artwork.
  readonly property int iconAlphaThreshold: 64
  // Measured icon sources -> { zoom, x0, y0, x1, y1 }: the artwork's bounds as
  // fractions of the icon's square box, before zooming.
  property var iconBounds: ({})

  function recordIconBounds(source, pixels) {
    var w = pixels.width, h = pixels.height, data = pixels.data
    var minX = w, minY = h, maxX = -1, maxY = -1
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (data[(y * w + x) * 4 + 3] <= root.iconAlphaThreshold) continue
        if (x < minX) minX = x
        if (x > maxX) maxX = x
        if (y < minY) minY = y
        if (y > maxY) maxY = y
      }
    }

    // An edge rarely lands on a pixel boundary: the outermost row or column is
    // only partly covered, and its opacity says by how much. Reading that back
    // puts the edge to a fraction of a pixel, which the bar needs to land it
    // exactly on a screen pixel at a size ten times smaller.
    function coverage(fromX, toX, fromY, toY) {
      var peak = 0
      for (var cy = fromY; cy <= toY; cy++) {
        for (var cx = fromX; cx <= toX; cx++) peak = Math.max(peak, data[(cy * w + cx) * 4 + 3])
      }
      return peak / 255
    }

    var bounds = { zoom: 1, x0: 0, y0: 0, x1: 1, y1: 1 }
    if (maxX >= 0) {
      var left = minX + 1 - coverage(minX, minX, minY, maxY)
      var right = maxX + coverage(maxX, maxX, minY, maxY)
      var top = minY + 1 - coverage(minX, maxX, minY, minY)
      var bottom = maxY + coverage(minX, maxX, maxY, maxY)
      // The Image letterboxes a non-square canvas into the square box, so place
      // the bounds in that box's coordinates before sizing against it.
      var side = Math.max(w, h)
      var x0 = ((side - w) / 2 + left) / side, x1 = ((side - w) / 2 + right) / side
      var y0 = ((side - h) / 2 + top) / side, y1 = ((side - h) / 2 + bottom) / side
      var zoom = Math.min(root.maxIconZoom, root.iconFill / Math.max(x1 - x0, y1 - y0))
      bounds = { zoom: zoom, x0: x0, y0: y0, x1: x1, y1: y1 }
    }

    var next = Object.assign({}, root.iconBounds)
    next[source] = bounds
    root.iconBounds = next
  }

  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

  // GridLayout's columnSpacing is dead space: the bar only dispatches a click
  // that lands on a registered target, and a gap between two cells belongs to
  // neither. Carry the gap as per-cell padding instead, so every pixel between
  // two workspaces belongs to one of them. The split puts the seam exactly
  // where columnSpacing had it, so nothing moves on screen.
  // One gap for every seam. The cells either side already bring their own
  // padding - an empty cell pads its digit inside a fixed box, an occupied one
  // ends in the spacer that balances its focus badge - so the seam only makes
  // up the difference. Sizing a seam from what sits either side of it went
  // wrong: it lands on one side of a cell but not the other, so a focused cell
  // on that boundary drew its badge visibly off-centre between its neighbours.
  readonly property real cellGap: root.vertical ? 0 : Style.space(2)
  readonly property real cellLeadPad: Math.floor(cellGap / 2)
  readonly property real cellTrailPad: cellGap - cellLeadPad

  implicitWidth: grid.implicitWidth + trailingGap
  implicitHeight: grid.implicitHeight

  // A double click on empty bar space toggles the bar's transparency, and one
  // that lands on a module falls through to it: the bar's slot overlay handles
  // single clicks and propagates composed events down, and nothing below
  // claims the double click. Two quick clicks in here are just two clicks -
  // focus a workspace, or a window twice - so claim it and let it stop.
  // A MouseArea only accepts a composed event it has a handler for, which is
  // why an explicit (if empty-bodied) onDoubleClicked is the whole mechanism.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.LeftButton
    propagateComposedEvents: true
    // Single clicks and holds still belong to the bar: it dispatches clicks to
    // the WidgetButtons in here, and a hold starts a module drag.
    onClicked: function(mouse) { mouse.accepted = false }
    onPressAndHold: function(mouse) { mouse.accepted = false }
    onDoubleClicked: function(mouse) { mouse.accepted = true }
  }

  GridLayout {
    id: grid
    anchors.fill: parent
    anchors.rightMargin: root.trailingGap
    columns: root.vertical ? 1 : root.workspaceIds().length
    columnSpacing: 0
    rowSpacing: root.vertical ? Style.space(2) : 0

    Repeater {
      model: root.workspaceIds()

      Item {
        id: cell
        required property int modelData
        required property int index

        readonly property var workspace: root.workspaceById(modelData)
        readonly property var liveToplevels: workspace !== null ? root.orderedToplevels(workspace.toplevels.values) : []
        // Minimized windows sort in among the rest by the spot they left.
        readonly property var toplevels: root.orderedToplevels(liveToplevels.concat(root.minimizedToplevels(modelData)))
        readonly property bool occupied: liveToplevels.length > 0
        readonly property bool maximized: root.workspaceMaximized(modelData)
        readonly property bool focused: root.monitor && root.monitor.activeWorkspace
          ? root.monitor.activeWorkspace.id === modelData
          : Hyprland.focusedWorkspace !== null && Hyprland.focusedWorkspace.id === modelData
        // Scales with the bar's height (size-horizontal in shell.toml), so a
        // taller bar makes the icons bigger and easier to hit, not just the
        // gaps around them. 0.58 is what a stock 26px bar used to get.
        readonly property real iconSize: Math.round(root.barSize * root.iconScale)
        // A gap sets visiting workspaces apart from the monitor's own.
        readonly property bool firstGuest: index > 0 && root.isGuest(modelData)
          && !root.isGuest(root.workspaceIds()[index - 1])
        readonly property real leadPad: root.vertical ? 0 : (index === 0 ? 0 : root.cellLeadPad)
          + (firstGuest ? Style.space(6) : 0)
        readonly property real trailPad: root.vertical || index === root.workspaceIds().length - 1
          ? 0 : root.cellTrailPad
        // On a side bar the cells stack, so the guest gap goes above instead.
        readonly property real topPad: root.vertical && firstGuest ? Style.space(6) : 0

        implicitWidth: row.implicitWidth + leadPad + trailPad
        implicitHeight: row.implicitHeight + topPad

        Rectangle {
          // Sized to the maximized outline's box (which keeps its geometry while
          // hidden), so the outline always sits flush on the badge with no gap.
          readonly property real normalLeft: row.x + Style.space(2)
          readonly property real outlineLeft: row.x + numberButton.x + maximizedOutline.x
          readonly property real badgeRight: row.x + row.implicitWidth - Style.space(2)
          anchors.verticalCenter: root.vertical ? undefined : row.verticalCenter
          // On a side bar the badge wraps the number and the icons under it.
          x: root.vertical ? Style.space(3) : Math.min(normalLeft, outlineLeft)
          y: root.vertical ? row.y : 0
          // Grow the right edge by the same amount the left edge reached out.
          width: root.vertical ? cell.width - Style.space(6) : badgeRight + (normalLeft - x) - x
          height: root.vertical ? row.height
            : Math.max(maximizedOutline.height, Math.min(parent.height, cell.iconSize + Style.space(4)))
          // Match the window corners (Hyprland decoration:rounding), capped so a
          // short badge doesn't collapse into a pill.
          radius: Math.min(Style.cornerRadius, height / 2)
          // Upstream paints this solid. Take the colour from the same fill system
          // every other control uses (`selected-color` in
          // ~/.config/omarchy/shell.toml, "foreground" by default, so it stays
          // neutral), but with its own opacity: `selected-fill-alpha` there is
          // shared by every highlight in the shell. Set "activeFillAlpha" on this
          // widget's entry in shell.json to change just this one.
          color: Util.alpha(Style.selectedStateColor(root.bar ? root.bar.barForeground : Color.foreground, Color.accent), root.activeFillAlpha)
          visible: cell.focused
        }

        // The bar only dispatches a click when it lands on a registered
        // WidgetButton, so every other pixel of the cell eats it: the gaps
        // between icons, the trailing pad, and the strip above and below the
        // icon row (icons are iconSize tall in a barSize tall cell). One
        // full-cell button makes the whole workspace block focus that
        // workspace, which is what a stray click in there was aiming at
        // anyway. Declared before the row so it stays underneath the icons
        // and leaves their hover tooltips alone.
        WidgetButton {
          id: cellButton
          anchors.fill: parent
          bar: root.bar
          labelVisible: false
          hasVisualContent: true
          onPressed: function(button) { root.focusWorkspace(cell.modelData) }
        }

        // Number, icons and end spacer in a row, or on a side bar stacked in a
        // column with the icons under the number.
        GridLayout {
          id: row
          anchors.fill: parent
          anchors.leftMargin: cell.leadPad
          anchors.rightMargin: cell.trailPad
          anchors.topMargin: cell.topPad
          columns: root.vertical ? 1 : 3
          columnSpacing: 0
          rowSpacing: 0

          WidgetButton {
            id: numberButton
            Layout.alignment: root.vertical ? Qt.AlignHCenter : Qt.AlignVCenter
            // The maximized outline spills past the button, so push the icons clear of it.
            Layout.rightMargin: !root.vertical && cell.maximized && icons.visible ? Style.space(4) : 0
            Layout.bottomMargin: root.vertical && cell.maximized && icons.visible ? Style.space(2) : 0
            bar: root.bar
            text: {
              var slot = (cell.modelData - 1) % root.workspacesPerMonitor + 1
              return slot === 10 ? "0" : String(slot)
            }
            foreground: root.bar ? root.bar.barForeground : Color.foreground
            useActiveColor: false
            fontSize: Math.round(Style.font.body * root.numberScale)
            opacity: cell.occupied || cell.focused ? 1 : 0.5
            horizontalMargin: 6
            verticalPadding: 6
            fixedWidth: root.vertical ? root.barSize : Style.space(14)
            fixedHeight: root.barSize
            onPressed: function() { root.focusWorkspace(cell.modelData) }

            // Outline the number while a window on this workspace is maximized.
            Rectangle {
              id: maximizedOutline
              anchors.centerIn: parent
              // Allowed to spill past the button's fixed width into the cell gap,
              // so the number gets breathing room without shifting the layout.
              width: numberButton.labelWidth + Style.space(10)
              height: Math.min(parent.height, cell.iconSize + Style.space(7))
              radius: Math.min(Style.cornerRadius, height / 2)
              color: "transparent"
              border.width: Math.max(1, Style.space(1))
              // Neutral: the bar's own text colour, softened.
              readonly property color tint: root.bar ? root.bar.barForeground : Color.foreground
              border.color: Qt.rgba(tint.r, tint.g, tint.b, 0.55)
              visible: cell.maximized
            }
          }

          Grid {
            id: icons
            Layout.alignment: root.vertical ? Qt.AlignHCenter : Qt.AlignVCenter
            columns: root.vertical ? 1 : Math.max(1, cell.toplevels.length)
            spacing: Style.space(2)
            visible: cell.toplevels.length > 0

            Repeater {
              model: cell.toplevels

              // The bar host lays its own MouseArea over every module slot to
              // drive widget drag-and-drop, and routes clicks from it into the
              // WidgetButton it finds in Bar.clickTargets under the cursor. A
              // plain MouseArea in here is underneath that overlay, so it never
              // sets the pointer cursor and only ever sees the composed click
              // the overlay chooses to let through - which it drops entirely
              // once the pointer drifts past the bar's drag threshold mid-click.
              // Registering each icon as a WidgetButton puts it in that registry,
              // so the hand cursor and the click both come from the same path
              // the workspace numbers already use. Its tooltip wiring replaces
              // the manual showTooltip/tooltipHovered plumbing too.
              WidgetButton {
                id: icon
                required property var modelData

                readonly property var hyprClient: root.clientFor(modelData)
                // Hyprland's class first: the toplevel's appId is fixed at map time, but
                // some apps re-class their window later (LibreOffice opens as
                // libreoffice-startcenter, then becomes libreoffice-calc/-writer).
                readonly property string windowClass: (hyprClient && hyprClient.class)
                  || (modelData.wayland && modelData.wayland.appId) || ""
                readonly property int windowPid: (hyprClient && hyprClient.pid) || 0
                readonly property bool isAgentWindow: windowClass === "org.omarchy.agent"
                readonly property bool isTerminalWindow: root.isTerminalClass(windowClass)
                readonly property bool isRdpWindow: root.isRdpClass(windowClass)
                readonly property bool agentDetectable: isAgentWindow || isTerminalWindow
                property string detectedAgentBinary: ""
                // Program in the foreground of a terminal window (see windowProbeScript).
                property string foregroundBinary: ""
                readonly property string windowTitle: modelData.title || ""

                // Unwrap omarchy-launch-tui's "org.omarchy.<binary>" convention
                // (org.omarchy.agent is handled separately, see isAgentWindow) so
                // lookups use the plain binary name a desktop entry or icon
                // theme would actually recognize.
                readonly property string lookupClass: (!isAgentWindow && windowClass.indexOf("org.omarchy.") === 0)
                  ? root.tuiBinaryName(windowClass)
                  : windowClass

                // Resolve through the app's desktop entry first, same as the Omarchy
                // app launcher menu does, since a window's app id often differs from
                // the icon name in its .desktop file (e.g. Slack, Obsidian).
                readonly property var desktopEntry: root.findDesktopEntry(lookupClass)
                readonly property string iconName: (desktopEntry && desktopEntry.icon) || lookupClass
                // org.omarchy.agent windows are agents by definition, so they take
                // the mark even before the probe names which one. A terminal only
                // gives its icon up once a known agent is actually found inside it.
                readonly property string overridePath: (isAgentWindow || detectedAgentBinary !== "")
                  ? root.agentIconsPath + root.agentIconNameFor(detectedAgentBinary) + ".svg"
                  : ""
                // A terminal running any other program takes that program's icon: an
                // exactly matching desktop entry's icon first, else a theme icon named
                // after the binary. Shells, and programs with neither, leave the
                // terminal's own icon.
                readonly property string foregroundIconPath: {
                  if (foregroundBinary === "" || root.knownShells.indexOf(foregroundBinary) !== -1) return ""
                  var entry = root.findExactDesktopEntry(foregroundBinary)
                  var name = (entry && entry.icon) || foregroundBinary
                  var themed = Quickshell.iconPath(name, true)
                  return themed !== "" ? root.sharpIconSource(name, themed) : ""
                }
                // An RDP session is never a terminal, so its mark cannot collide
                // with the foreground-program icon below.
                readonly property string imageSource: overridePath !== "" ? Util.fileUrl(overridePath)
                  : isRdpWindow ? root.rdpIconSource
                  : foregroundIconPath !== "" ? foregroundIconPath
                  : iconName !== "" ? root.sharpIconSource(iconName, Quickshell.iconPath(iconName, "application-x-executable")) : ""
                // Until an icon is measured (or with normalizing off) its artwork
                // is taken to fill the whole box.
                readonly property var bounds: (root.normalizeIcons && root.iconBounds[imageSource])
                  || { zoom: 1, x0: 0, y0: 0, x1: 1, y1: 1 }

                bar: root.bar
                labelVisible: false
                // WidgetButton hides itself unless it has content to paint; the
                // image is that content, so gate on the image having loaded -
                // this keeps the old `visible: status === Image.Ready` behaviour.
                hasVisualContent: image.status === Image.Ready
                readonly property bool minimized: root.isMinimized(modelData)
                tooltipText: minimized ? (windowTitle !== "" ? windowTitle + " (minimized)" : "Minimized") : windowTitle
                // Dim the windows hidden behind another tab in their group, so the
                // bright icon is the one on screen, and minimized ones.
                dimmed: minimized || root.behindGroupTab(modelData)
                fixedWidth: root.vertical ? root.barSize : cell.iconSize
                // Full bar height, so the button sits flush with the bar's edges
                // and the image below can centre itself on the bar, not on
                // wherever the row layout rounded a shorter box to. On a side
                // bar that's the full bar width instead, one icon tall.
                fixedHeight: root.vertical ? cell.iconSize : root.barSize
                // The bar hands a click to the last-registered button under the
                // pointer, and the full-cell button sits under every icon. Buttons
                // register on creation and again whenever the bar changes, in no
                // fixed order, so re-register icons once the rest have, or the cell
                // can end up on top and swallow icon clicks.
                Component.onCompleted: Qt.callLater(icon.syncClickRegistration)
                Connections {
                  target: root
                  function onBarChanged() { Qt.callLater(icon.syncClickRegistration) }
                }
                onPressed: function(button) {
                  if (button === Qt.RightButton) return root.openWindowMenu(icon.modelData, icon, cell.modelData)
                  if (icon.minimized) return root.restoreWindow(icon.modelData, cell.modelData)
                  if (cell.maximized || root.inGroup(icon.modelData)) root.focusWindow(icon.modelData)
                  else root.revealWindow(icon.modelData, cell.modelData)
                }

                Image {
                  id: image
                  // Drawn at exactly its on-screen pixel size, starting on a whole
                  // screen pixel, so the texture maps 1:1 onto the screen. Anything
                  // else gets resampled on the way, and a thin edge like foot's frame
                  // smears into a dim extra row: the icon then reads a pixel taller
                  // than it is wide and sits a pixel off-centre in the bar.
                  // The bar window renders at the monitor's own (fractional) scale,
                  // so that is the pixel grid to land on.
                  readonly property real dpr: root.monitor && root.monitor.scale > 0 ? root.monitor.scale
                    // Screen's ratio is the output's whole-number scale (2 at 1.25);
                    // the window's is what it actually renders at.
                    : (root.QsWindow && root.QsWindow.window ? root.QsWindow.window.devicePixelRatio : Screen.devicePixelRatio)
                  readonly property int barPx: Math.round(root.barSize * dpr)

                  function misalignment(edge) { return Math.abs(edge - Math.round(edge)) }

                  // A whole-pixel size near the intended one, picked so the artwork's
                  // own edges (which sit inside the canvas at fractional offsets)
                  // also fall on pixel boundaries, and so what the artwork leaves of
                  // the bar's height splits evenly above and below it.
                  readonly property int sidePx: {
                    var b = icon.bounds
                    var target = cell.iconSize * b.zoom * dpr
                    var best = Math.max(1, Math.round(target)), bestCost = Infinity
                    for (var px = Math.max(1, Math.floor(target) - 1); px <= Math.ceil(target) + 1; px++) {
                      var height = Math.round(b.y1 * px) - Math.round(b.y0 * px)
                      var cost = misalignment(b.x0 * px) + misalignment(b.x1 * px)
                        + misalignment(b.y0 * px) + misalignment(b.y1 * px)
                        + ((barPx - height) % 2 !== 0 ? 0.5 : 0)
                        + Math.abs(px - target) * 0.25
                      if (cost < bestCost) { best = px; bestCost = cost }
                    }
                    return best
                  }
                  readonly property int artTopPx: Math.round(icon.bounds.y0 * sidePx)
                  readonly property int artHeightPx: Math.round(icon.bounds.y1 * sidePx) - artTopPx

                  // The row lays icons out on whole logical pixels, which fall
                  // between screen pixels at a fractional scale, so snap against
                  // where the button really sits. The reads of each ancestor's x
                  // are only there to re-run this on relayout.
                  readonly property real originX: {
                    icon.x; icons.x; row.x; cell.x; grid.x; root.x
                    return icon.mapToItem(null, 0, 0).x
                  }
                  // On a side bar the icons stack, so they land between screen
                  // pixels going down too: snap that edge the same way.
                  readonly property real originY: {
                    if (!root.vertical) return 0
                    icon.y; icons.y; row.y; cell.y; grid.y; root.y
                    return icon.mapToItem(null, 0, 0).y
                  }
                  x: Math.round((originX + icon.width / 2) * dpr - (icon.bounds.x0 + icon.bounds.x1) * sidePx / 2) / dpr - originX
                  y: root.vertical
                    ? Math.round((originY + icon.height / 2) * dpr - (icon.bounds.y0 + icon.bounds.y1) * sidePx / 2) / dpr - originY
                    : (Math.floor((barPx - artHeightPx) / 2) - artTopPx) / dpr
                  width: sidePx / dpr
                  height: sidePx / dpr
                  sourceSize.width: sidePx
                  sourceSize.height: sidePx
                  source: icon.imageSource
                  fillMode: Image.PreserveAspectFit
                  asynchronous: true
                  smooth: true
                }

                // Reads the icon's pixels to find its opaque bounds. Canvas is the
                // only QML type that exposes pixel data; createImageData hands back
                // the loaded image itself, so this never needs to paint anything.
                Canvas {
                  id: boundsProbe
                  width: 1
                  height: 1
                  opacity: 0
                  readonly property string target: root.normalizeIcons && icon.imageSource !== ""
                    && !root.iconBounds[icon.imageSource] ? icon.imageSource : ""

                  function measure() {
                    if (target === "") return
                    if (isImageLoaded(target)) requestPaint()
                    else loadImage(target)
                  }

                  onTargetChanged: measure()
                  Component.onCompleted: measure()
                  onImageLoaded: requestPaint()
                  onPaint: {
                    var source = target
                    if (source === "" || !isImageLoaded(source)) return
                    root.recordIconBounds(source, getContext("2d").createImageData(source))
                    unloadImage(source)
                  }
                }

                // Unlike an agent window, a terminal outlives the agent run inside
                // it, so a single probe at load would pin the wrong mark for the
                // rest of the window's life. Re-probe on a slow poll, and again the
                // moment the title changes - a terminal rewrites its title when the
                // foreground program changes, which is exactly the event of interest.
                Process {
                  id: agentProbe
                  property bool sawAgent: false
                  property bool sawForeground: false

                  function probe() {
                    // Hyprland's openwindow event carries only address, class and
                    // title, so a freshly opened window has no pid until the next
                    // clients snapshot covers it. onWindowPidChanged probes again
                    // the moment it does.
                    if (icon.windowPid <= 0) return
                    if (running || !icon.agentDetectable) return
                    sawAgent = false
                    sawForeground = false
                    running = true
                  }

                  command: ["bash", "-c", root.windowProbeScript(icon.windowPid, icon.isTerminalWindow)]
                  stdout: SplitParser {
                    onRead: function(line) {
                      var trimmed = String(line || "").trim()
                      if (trimmed.indexOf("agent:") === 0) {
                        agentProbe.sawAgent = true
                        icon.detectedAgentBinary = trimmed.slice("agent:".length)
                      } else if (trimmed.indexOf("fg:") === 0) {
                        agentProbe.sawForeground = true
                        icon.foregroundBinary = trimmed.slice("fg:".length)
                      }
                    }
                  }
                  // A run that named nothing means the program has exited; clearing
                  // here is what hands the terminal its own icon back.
                  onExited: {
                    if (!agentProbe.sawAgent) icon.detectedAgentBinary = ""
                    if (!agentProbe.sawForeground) icon.foregroundBinary = ""
                  }
                }

                onWindowTitleChanged: agentProbe.probe()
                onWindowPidChanged: agentProbe.probe()

                Timer {
                  interval: 4000
                  repeat: true
                  triggeredOnStart: true
                  running: icon.agentDetectable
                  onTriggered: agentProbe.probe()
                }
              }
            }
          }

          // Mirrors the empty space WidgetButton's centered label leaves inside
          // its fixed-width box, so the badge gets the same breathing room after
          // the rightmost icon as it does before the workspace number.
          // On a side bar it's a strip under the last icon instead.
          Item {
            Layout.alignment: Qt.AlignVCenter
            visible: icons.visible
            width: icons.visible && !root.vertical ? Math.max(0, (numberButton.width - numberButton.labelWidth) / 2) : 0
            height: icons.visible && root.vertical ? Style.space(4) : 0
          }
        }
      }
    }
  }

  // Styled after the tray's own context menu, so the two read as one.
  PopupCard {
    id: windowMenu
    anchorItem: root.menuAnchor || root
    bar: root.bar
    owner: root
    open: root.windowMenuOpen
    padding: Style.space(8)
    readonly property color tint: root.bar ? root.bar.foreground : Color.foreground
    readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
    borderColor: Qt.rgba(tint.r, tint.g, tint.b, 0.45)
    contentWidth: windowMenu.fittedContentWidth(Style.space(232))
    contentHeight: windowMenu.fittedContentHeight(menuColumn.implicitHeight)

    Column {
      id: menuColumn
      anchors.fill: parent
      spacing: 0

      Text {
        textFormat: Text.PlainText
        width: parent.width
        height: Style.space(26)
        leftPadding: Style.space(10)
        rightPadding: Style.space(10)
        verticalAlignment: Text.AlignVCenter
        text: root.menuWindowTitle
        color: Qt.darker(windowMenu.tint, 1.4)
        font.family: windowMenu.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        visible: text !== ""
      }

      Item {
        width: parent.width
        implicitHeight: Style.space(30)
        visible: root.menuEntry !== null

        Rectangle {
          anchors.fill: parent
          radius: Math.max(2, Style.cornerRadius)
          color: newMouse.containsMouse ? Style.hoverFillFor(windowMenu.tint, windowMenu.tint) : "transparent"
        }

        Text {
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          anchors.left: parent.left
          anchors.leftMargin: Style.space(10)
          anchors.right: parent.right
          anchors.rightMargin: Style.space(10)
          text: "New window"
          color: windowMenu.tint
          font.family: windowMenu.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        MouseArea {
          id: newMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.launchEntry(root.menuEntry)
        }
      }

      Item {
        width: parent.width
        implicitHeight: Style.space(30)

        Rectangle {
          anchors.fill: parent
          radius: Math.max(2, Style.cornerRadius)
          color: minimizeMouse.containsMouse ? Style.hoverFillFor(windowMenu.tint, windowMenu.tint) : "transparent"
        }

        Text {
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          anchors.left: parent.left
          anchors.leftMargin: Style.space(10)
          anchors.right: parent.right
          anchors.rightMargin: Style.space(10)
          text: root.menuWindowMinimized ? "Restore" : "Minimize"
          color: windowMenu.tint
          font.family: windowMenu.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        MouseArea {
          id: minimizeMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: {
            if (root.menuWindowMinimized) {
              root.close()
              root.restoreWindow(root.menuToplevel, root.menuWorkspaceId)
            } else {
              root.minimizeWindow(root.menuToplevel, root.menuWorkspaceId)
            }
          }
        }
      }

      Item {
        width: parent.width
        implicitHeight: Style.space(30)

        Rectangle {
          anchors.fill: parent
          radius: Math.max(2, Style.cornerRadius)
          color: closeMouse.containsMouse ? Style.hoverFillFor(windowMenu.tint, windowMenu.tint) : "transparent"
        }

        Text {
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          anchors.left: parent.left
          anchors.leftMargin: Style.space(10)
          anchors.right: parent.right
          anchors.rightMargin: Style.space(10)
          text: "Close"
          color: windowMenu.tint
          font.family: windowMenu.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        MouseArea {
          id: closeMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.closeWindow(root.menuToplevel)
        }
      }
    }
  }
}
