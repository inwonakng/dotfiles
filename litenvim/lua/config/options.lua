vim.g.mapleader = " "
vim.g.maplocalleader = "\\"
vim.g.have_nerd_font = false
vim.g.autoformat = false

if vim.env.PYTHON_DEFAULT_PATH ~= nil then
  vim.g.python3_host_prog = vim.env.PYTHON_DEFAULT_PATH .. "/python"
end
vim.g.markdown_recommended_style = 0
vim.opt.sessionoptions = "buffers,curdir,folds,help,tabpages,winsize,terminal"

vim.filetype.add({
  extension = {
    mdx = 'markdown'
  }
})
-- Every yank goes to the clipboard. Off the Mac (servers, WSL; over SSH, Rex or
-- tmux), copy through the terminal with OSC 52 so the text reaches the clipboard
-- of the device showing the terminal. Paste returns the last copy instead of
-- asking the terminal, since terminals often don't answer clipboard reads.
vim.opt.clipboard = "unnamedplus"
local has_osc52, osc52 = pcall(require, "vim.ui.clipboard.osc52")
if vim.fn.has("mac") == 0 and has_osc52 then
  local copies = {}
  local function copy(reg)
    local send = osc52.copy(reg)
    return function(lines, regtype)
      copies[reg] = { lines, regtype }
      send(lines, regtype)
    end
  end
  local function paste(reg)
    return function()
      return copies[reg] or { {}, "v" }
    end
  end
  vim.g.clipboard = {
    name = "OSC 52",
    copy = { ["+"] = copy("+"), ["*"] = copy("*") },
    paste = { ["+"] = paste("+"), ["*"] = paste("*") },
  }
end

vim.opt.number = true
vim.opt.relativenumber = true
vim.opt.mouse = "a"
vim.opt.breakindent = true
vim.opt.undofile = true
vim.opt.ignorecase = true
vim.opt.smartcase = true
vim.opt.signcolumn = "yes"
vim.opt.updatetime = 250
vim.opt.splitright = true
vim.opt.splitbelow = true
vim.opt.list = true
vim.opt.listchars = { tab = "» ", trail = "·", nbsp = "␣" }
vim.opt.inccommand = "split"
vim.opt.wildmode = "noselect:full"
vim.opt.cursorline = true
vim.opt.tabstop = 4
vim.opt.softtabstop = 4
vim.opt.expandtab = true
vim.opt.smartindent = true
vim.opt.shiftwidth = 4
vim.opt.linebreak = true
vim.opt.breakindent = true
vim.opt.termguicolors = true
vim.opt.spelllang = { "en_us" }
vim.opt.ignorecase = true
-- change where the swap files are stored
vim.opt.directory = vim.fn.stdpath("data") .. "/swp"

-- enable the new ui 
require("vim._core.ui2").enable({})
