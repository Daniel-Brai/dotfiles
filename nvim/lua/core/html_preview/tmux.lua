-- Shows terminal-browser in a tmux pane to the right of Neovim.

local M = {}

local pane = nil

local function alive(id)
	local out = vim.system({ "tmux", "display-message", "-p", "-t", id, "#{pane_id}" }, { text = true }):wait()
	return out.code == 0 and vim.trim(out.stdout) == id
end

function M.is_open()
	return pane ~= nil and alive(pane)
end

function M.close()
	if pane then
		vim.system({ "tmux", "kill-pane", "-t", pane }):wait()
	end
	pane = nil
end

function M.open(url)
	M.close()
	if not vim.env.TMUX then
		vim.ui.open(url)
		vim.notify("HTML preview: not in tmux, opened " .. url .. " in your browser")
		return
	end
	if vim.fn.executable("terminal-browser") == 0 then
		vim.notify("HTML preview: terminal-browser is not on PATH", vim.log.levels.ERROR)
		return
	end
	local out = vim.system({
		"tmux",
		"split-window",
		"-h",
		"-d",
		"-l",
		"50%",
		"-e",
		"DO_NOT_TRACK=1",
		"-P",
		"-F",
		"#{pane_id}",
		"terminal-browser open " .. vim.fn.shellescape(url),
	}, { text = true }):wait()
	if out.code ~= 0 then
		vim.notify("HTML preview: tmux split failed: " .. out.stderr, vim.log.levels.ERROR)
		return
	end
	pane = vim.trim(out.stdout)
end

return M
