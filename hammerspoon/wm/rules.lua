local routes = {
    ["com.apple.mail"] = "M", ["com.tinyspeck.slackmacgap"] = "M",
    ["com.apple.iCal"] = "C", ["com.apple.Safari"] = "0",
    ["org.mozilla.firefox"] = "2", ["com.mitchellh.ghostty"] = "1",
    ["com.apple.Notes"] = "N", ["md.obsidian"] = "N",
    ["net.sourceforge.skim-app.skim"] = "V", ["org.zotero.zotero"] = "R",
    ["Cisco-Systems.Spark"] = "W", ["com.microsoft.teams2"] = "W", ["us.zoom.xos"] = "W",
    ["com.valvesoftware.steam.helper"] = "G", ["unity.Klei.Oxygen Not Included"] = "G",
}
local floats = {
    ["com.apple.finder"] = true, ["com.apple.ActivityMonitor"] = true,
    ["com.apple.systempreferences"] = true, ["ch.protonvpn.mac"] = true,
    ["com.cisco.secureclient.gui"] = true,
}

return function(bundle, name, title)
    local floating = floats[bundle] or name == "Local Relay"
        or (bundle == "com.apple.Safari" and title == "Bitwarden")
        or (bundle == "org.mozilla.firefox" and title:find("Extension: (Bitwarden Password Manager)", 1, true))
        or (bundle == "org.zotero.zotero" and title:find("Move to Trash", 1, true))
    return routes[bundle], not not floating
end
