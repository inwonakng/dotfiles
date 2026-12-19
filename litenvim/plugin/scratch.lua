vim.api.nvim_create_user_command("ScratchNote", function()
	local dir = vim.fs.joinpath(vim.env.XDG_DATA_HOME or "~/.local/share", "scratch")
	dir = vim.fs.normalize(dir)
	vim.fn.mkdir(dir, "p", 448) -- 0700
	local seconds, micros = vim.uv.gettimeofday()
	local name = ("%s-%06d.md"):format(os.date("%Y-%m-%d-%H%M%S", seconds), micros)
	vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, name)))
end, { desc = "New scratch note" })

vim.keymap.set("n", "<leader>nn", "<cmd>ScratchNote<cr>", { desc = "New scratch note" })
