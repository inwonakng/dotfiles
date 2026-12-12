require("hs.ipc")

local rexPicker = require("rex.picker")
rexPicker.start()

rift = require("rift")
rift.start()

local editPopup = require("edit-popup")
editPopup.start()

local scroll = require("scroll")
local hints = require("hints")
scroll.start()
hints.start()

hs.shutdownCallback = function()
    rexPicker.stop()
    hints.stop()
    scroll.stop()
    editPopup.stop()
    rift.stop()
end
