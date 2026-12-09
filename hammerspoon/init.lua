require("hs.ipc")

rift = require("rift")
rift.start()

local editPopup = require("edit-popup")
editPopup.start()

local scroll = require("scroll")
local hints = require("hints")
scroll.start()
hints.start()

hs.shutdownCallback = function()
    hints.stop()
    scroll.stop()
    editPopup.stop()
    rift.stop()
end
