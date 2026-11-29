return {
	-- Rust
	{
		"mrcjkb/rustaceanvim",
		version = "^9", -- Recommended; v9 needs Neovim 0.12 and drops the deprecated LSP calls
		lazy = false,
	},
	{
		"mrcjkb/haskell-tools.nvim",
		-- To avoid being surprised by breaking changes,
		-- I recommend you set a version range
		version = "^10",
		-- This plugin implements proper lazy-loading (see :h lua-plugin-lazy).
		-- No need for lazy.nvim to lazy-load it.
		lazy = false,
	},
}
