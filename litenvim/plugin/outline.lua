vim.pack.add({ "https://github.com/hedyhli/outline.nvim" })

require("outline").setup({
	preview_window = {
		auto_preview = true,
		open_hover_on_preview = true,
		width = 30, -- Percentage or integer of columns
		min_width = 50,
	},
})

vim.keymap.set("n", "<leader>cs", "<cmd>Outline<CR>", { desc = "Code Symbols" })
