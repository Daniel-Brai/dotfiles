-- Nvim Base Settings
require("core.options")
require("core.keymaps")

-- Lazy plugin manager
local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not (vim.uv or vim.loop).fs_stat(lazypath) then
	local lazyrepo = "https://github.com/folke/lazy.nvim.git"
	local out = vim.fn.system({ "git", "clone", "--filter=blob:none", "--branch=stable", lazyrepo, lazypath })
	if vim.v.shell_error ~= 0 then
		error("Error cloning lazy.nvim:\n" .. out)
	end
end

vim.opt.rtp:prepend(lazypath)

require("lazy").setup({
	require("plugins.ui"),
	require("plugins.treesitter"),
	require("plugins.telescope"),
	require("plugins.autocompletion"),
	require("plugins.autoformat"),
	require("plugins.autolint"),
	require("plugins.lsp"),
	require("plugins.lsp-utils"),
	require("plugins.tla"),
	require("plugins.rocq"),
	require("plugins.java"),
	require("plugins.dap"),
	require("plugins.misc"),
})

-- C/C++: :CNew, :CBuild/:CRun/:CTest, :CGdb, :CAsm ... (keymaps attach in C, C++ and CMake buffers)
require("core.cc_build")
require("core.cc_new")
