module.exports = {
  mode: "tiling", // "tiling" or "normal". Ctrl-W 3 toggles and remembers the choice.
  // Override individual SpoonWM defaults here. false disables a shortcut.
  keybindings: {
    // leader: [["ctrl"], "space"],
    // focusLeft: [["alt"], "left"], moveLeft: [["alt", "shift"], "left"],
    // directions: { left: "h", down: "j", up: "k", right: "l" },
    // workspaceMods: ["alt"], sendWorkspaceMods: ["alt", "shift"],
    // picker: [["cmd"], "tab"], pickerAll: [["cmd", "ctrl"], "tab"],
    // finder: false, menu: { resize: "r", reload: "R", help: "?" },
  },
  layout: {
    default: "scrolling",
    gap: 5,
    resizeStep: 0.05,
    scrolling: { width: 0.9, minWidth: 0.3, maxWidth: 0.9 },
    bsp: { ratio: 0.5, minRatio: 0.1, maxRatio: 0.9 },
    popup: { width: 0.8, height: 0.85 },
  },

  displays: {
    // Ctrl-W d, then press the display number to copy its UUID.
    // desk: "PASTE-UUID-HERE",
  },

  workspaces: {
    names: "0123456789ABCGIMNOPQRSTUVWXY",
    overrides: {
      // Display pins apply only while connected. Layout and width are defaults.
      // "1": { display: "desk", width: 0.65 },
      // N: { layout: "bsp" },
    },
  },

  rules: [
    // Match app name or bundle ID exactly; title is a RegExp. All fields
    // on a rule must match. Later rules override only the properties they set.
    // Use Alt+Shift+D to see the focused window's properties and matching rules.
    { bundle: "com.apple.mail", workspace: "M" },
    { bundle: "com.tinyspeck.slackmacgap", workspace: "M" },
    { bundle: "com.apple.iCal", workspace: "C" },
    { bundle: "com.apple.Safari", workspace: "0" },
    { bundle: "org.mozilla.firefox", workspace: "2" },
    { bundle: "com.superlogical.rex", workspace: "1" },
    { bundle: "com.apple.Notes", workspace: "N" },
    { bundle: "md.obsidian", workspace: "N" },
    { bundle: "net.sourceforge.skim-app.skim", workspace: "V" },
    { bundle: "org.zotero.zotero", workspace: "R" },
    { bundle: "Cisco-Systems.Spark", workspace: "W" },
    { bundle: "com.microsoft.teams2", workspace: "W" },
    { bundle: "us.zoom.xos", workspace: "W" },
    { bundle: "com.valvesoftware.steam.helper", workspace: "G" },
    { bundle: "unity.Klei.Oxygen Not Included", workspace: "G" },

    { bundle: "com.apple.finder", floating: true },
    { bundle: "com.apple.ActivityMonitor", floating: true },
    { bundle: "com.apple.systempreferences", floating: true },
    { bundle: "com.apple.Passwords", floating: true },
    { bundle: "ch.protonvpn.mac", floating: true },
    { bundle: "com.cisco.secureclient.gui", floating: true },
    { app: "Local Relay", workspace: "1", floating: true },
    // macOS privacy prompts ("... would like to record this screen", etc.)
    { bundle: "com.apple.accessibility.universalAccessAuthWarn", floating: true },
    { bundle: "com.apple.Safari", title: /^Bitwarden$/, floating: true },
    { bundle: "org.mozilla.firefox", title: /Extension: \(Bitwarden Password Manager\)/, floating: true },
    { bundle: "org.zotero.zotero", title: /Move to Trash/, floating: true },
  ],
}
