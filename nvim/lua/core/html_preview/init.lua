-- Live preview of the current HTML or Markdown file.
-- Markdown is rendered the way GitHub shows it.
-- toggle("window") renders it in a Neovim split, toggle("pane") in a tmux pane.
-- A live-reload server roots at the project, and saving any file under it reloads the page.

local uv = vim.uv
local server_mod = require("core.html_preview.server")
local markdown = require("core.html_preview.markdown")

local BACKENDS = {
	window = require("core.html_preview.embed"),
	pane = require("core.html_preview.tmux"),
}

local M = {}

local PREVIEWABLE = { html = true, htm = true, xhtml = true, svg = true }

local state = { server = nil, file = nil, backend = nil }

local function project_root(file)
	local root = vim.fs.root(file, { ".git", "package.json", "index.html" })
	if root then
		return uv.fs_realpath(root)
	end
	return uv.fs_realpath(vim.fs.dirname(file))
end

local function ensure_server(root)
	if state.server and state.server.root == root then
		return state.server
	end
	if state.server then
		state.server.close()
	end
	state.server = server_mod.start(root)
	return state.server
end

function M.stop()
	for _, backend in pairs(BACKENDS) do
		backend.close()
	end
	if state.server then
		state.server.close()
	end
	state = { server = nil, file = nil, backend = nil }
end

-- Opens the preview, switches it to the current file, or closes it when it already shows this
-- file or the current file can't be previewed.
function M.toggle(kind)
	local backend = BACKENDS[kind]
	local file = uv.fs_realpath(vim.api.nvim_buf_get_name(0))
	if not file and state.backend then
		M.stop()
		return
	end
	if not file then
		vim.notify("HTML preview: save the file first", vim.log.levels.WARN)
		return
	end
	-- Only HTML and Markdown can be previewed. From any other file (a .v, a .lua ...) the key
	-- closes an open preview instead of pointing the browser at something it would show blank.
	local ext = vim.fn.fnamemodify(file, ":e"):lower()
	if not (PREVIEWABLE[ext] or markdown.is_markdown(ext)) then
		if state.backend then
			M.stop()
		else
			vim.notify("HTML preview: only HTML and Markdown files can be previewed", vim.log.levels.INFO)
		end
		return
	end
	if state.backend == kind and state.file == file and backend.is_open() then
		M.stop()
		return
	end
	M.open(kind, file)
end

-- Opens the preview of file without leaving the current window.
function M.open(kind, file)
	local backend = BACKENDS[kind]
	for name, other in pairs(BACKENDS) do
		if name ~= kind then
			other.close()
		end
	end
	if markdown.is_markdown(vim.fn.fnamemodify(file, ":e"):lower()) then
		markdown.install_assets(function(failed)
			if #failed > 0 then
				vim.notify("HTML preview: could not download " .. table.concat(failed, ", "), vim.log.levels.WARN)
				return
			end
			if state.server then
				state.server.reload()
			end
		end)
	end
	local server = ensure_server(project_root(file))
	state.file = file
	state.backend = kind
	backend.open(server.url_for(file))
end

-- Restarts Neovim with :restart so config changes load, keeping open files and splits.
-- An open preview is closed first so the session does not save it, then reopened afterwards.
function M.restart()
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.bo[buf].modified and vim.bo[buf].buftype == "" then
			vim.notify("Restart: save or discard changes in " .. vim.api.nvim_buf_get_name(buf) .. " first", vim.log.levels.WARN)
			return
		end
	end
	local kind = state.backend
	local file = state.file
	M.stop()
	if not kind then
		vim.cmd("restart")
		return
	end
	local reopen = string.format("lua require('core.html_preview').open(%q, %q)", kind, file)
	vim.cmd("restart " .. reopen)
end

vim.api.nvim_create_autocmd("BufWritePost", {
	group = vim.api.nvim_create_augroup("HtmlPreviewReload", { clear = true }),
	callback = function(event)
		local saved = uv.fs_realpath(event.match)
		if state.server and saved and server_mod.contains(state.server.root, saved) then
			state.server.reload()
		end
	end,
})

vim.api.nvim_create_autocmd("VimLeavePre", {
	group = vim.api.nvim_create_augroup("HtmlPreviewCleanup", { clear = true }),
	callback = M.stop,
})

return M
