-- Match app name or bundle ID exactly; title is a Lua pattern. All fields
-- on a rule must match. Later rules override only the properties they set.
-- Use Alt+Shift+D to see the focused window's properties and matching rules.
return {
    { bundle = "com.apple.mail", workspace = "M" },
    { bundle = "com.tinyspeck.slackmacgap", workspace = "M" },
    { bundle = "com.apple.iCal", workspace = "C" },
    { bundle = "com.apple.Safari", workspace = "0" },
    { bundle = "org.mozilla.firefox", workspace = "2" },
    { bundle = "com.mitchellh.ghostty", workspace = "1" },
    { bundle = "com.apple.Notes", workspace = "N" },
    { bundle = "md.obsidian", workspace = "N" },
    { bundle = "net.sourceforge.skim-app.skim", workspace = "V" },
    { bundle = "org.zotero.zotero", workspace = "R" },
    { bundle = "Cisco-Systems.Spark", workspace = "W" },
    { bundle = "com.microsoft.teams2", workspace = "W" },
    { bundle = "us.zoom.xos", workspace = "W" },
    { bundle = "com.valvesoftware.steam.helper", workspace = "G" },
    { bundle = "unity.Klei.Oxygen Not Included", workspace = "G" },

    { bundle = "com.apple.finder", floating = true },
    { bundle = "com.apple.ActivityMonitor", floating = true },
    { bundle = "com.apple.systempreferences", floating = true },
    { bundle = "ch.protonvpn.mac", floating = true },
    { bundle = "com.cisco.secureclient.gui", floating = true },
    { app = "Local Relay", floating = true },
    { bundle = "com.apple.Safari", title = "^Bitwarden$", floating = true },
    { bundle = "org.mozilla.firefox", title = "Extension: %(Bitwarden Password Manager%)", floating = true },
    { bundle = "org.zotero.zotero", title = "Move to Trash", floating = true },
}
