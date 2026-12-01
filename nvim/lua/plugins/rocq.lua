-- Rocq: goals panel, stepping, queries, build and test. Options go in vim.g.rocq_tools
return {
	{
		"Daniel-Brai/rocq-tools.nvim",
		version = "^0.2",
		-- It loads itself on the first .v buffer
		lazy = false,
	},
}
