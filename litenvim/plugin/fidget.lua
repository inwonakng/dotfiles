vim.pack.add({ "https://github.com/j-hui/fidget.nvim" })

vim.api.nvim_create_autocmd("LspAttach", {
	once = true,
	callback = function()
		local fidget = require("fidget")
		fidget.setup({
			progress = {
				suppress_on_insert = true,
				display = {
					done_ttl = 2,
					done_icon = tools.ui.icons.ok,
					progress_icon = {
						pattern = {
							" 󰫃 ",
							" 󰫄 ",
							" 󰫅 ",
							" 󰫆 ",
							" 󰫇 ",
							" 󰫈 ",
						},
					},
					done_style = "NonText",
					group_style = "NonText",
					icon_style = "NonText",
					progress_style = "NonText",
				},
			},
			notification = {
				window = {
					border_hl = "LspCodeLens",
					normal_hl = "LspCodeLens",
					winblend = 30,
					border = "solid",
					relative = "win",
				},
			},
		})
	end,
})
