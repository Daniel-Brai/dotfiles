-- Shows terminal-browser inside a Neovim window using its embedded mode.
-- The browser writes page frames to the terminal as a kitty graphics image.
-- This window is a terminal buffer filled with kitty unicode placeholders that mark where the image goes.
-- Keys and mouse events typed in the window arrive as raw terminal bytes and are forwarded to the browser.
-- Protocol: https://github.com/zenbu-labs/terminal-browser/tree/main/examples/embedded

local uv = vim.uv
local bit = require("bit")
local ffi = require("ffi")

pcall(ffi.cdef, [[
struct html_preview_winsize { unsigned short ws_row, ws_col, ws_xpixel, ws_ypixel; };
]])
pcall(ffi.cdef, [[
int ioctl(int fd, unsigned long request, ...);
]])

local TIOCGWINSZ = 0x5413
local O_RDONLY_NOCTTY_NONBLOCK = 2304
local DEFAULT_CELL = { 10, 20 }
local LOG = vim.fn.stdpath("log") .. "/html-preview.log"

local PLACEHOLDER = vim.fn.nr2char(0x10EEEE, 1)

-- Row and column numbers are encoded as combining marks after the placeholder, in this order.
-- See https://sw.kovidgoyal.net/kitty/graphics-protocol/#unicode-placeholders
local DIACRITICS = {}
for _, codepoint in ipairs({
	0x0305, 0x030d, 0x030e, 0x0310, 0x0312, 0x033d, 0x033e, 0x033f, 0x0346, 0x034a,
	0x034b, 0x034c, 0x0350, 0x0351, 0x0352, 0x0357, 0x035b, 0x0363, 0x0364, 0x0365,
	0x0366, 0x0367, 0x0368, 0x0369, 0x036a, 0x036b, 0x036c, 0x036d, 0x036e, 0x036f,
	0x0483, 0x0484, 0x0485, 0x0486, 0x0487, 0x0592, 0x0593, 0x0594, 0x0595, 0x0597,
	0x0598, 0x0599, 0x059c, 0x059d, 0x059e, 0x059f, 0x05a0, 0x05a1, 0x05a8, 0x05a9,
	0x05ab, 0x05ac, 0x05af, 0x05c4, 0x0610, 0x0611, 0x0612, 0x0613, 0x0614, 0x0615,
	0x0616, 0x0617, 0x0657, 0x0658, 0x0659, 0x065a, 0x065b, 0x065d, 0x065e, 0x06d6,
	0x06d7, 0x06d8, 0x06d9, 0x06da, 0x06db, 0x06dc, 0x06df, 0x06e0, 0x06e1, 0x06e2,
	0x06e4, 0x06e7, 0x06e8, 0x06eb, 0x06ec, 0x0730, 0x0732, 0x0733, 0x0735, 0x0736,
	0x073a, 0x073d, 0x073f, 0x0740, 0x0741, 0x0743, 0x0745, 0x0747, 0x0749, 0x074a,
	0x07eb, 0x07ec, 0x07ed, 0x07ee, 0x07ef, 0x07f0, 0x07f1, 0x07f3, 0x0816, 0x0817,
	0x0818, 0x0819, 0x081b, 0x081c, 0x081d, 0x081e, 0x081f, 0x0820, 0x0821, 0x0822,
	0x0823, 0x0825, 0x0826, 0x0827, 0x0829, 0x082a, 0x082b, 0x082c, 0x082d, 0x0951,
	0x0953, 0x0954, 0x0f82, 0x0f83, 0x0f86, 0x0f87, 0x135d, 0x135e, 0x135f, 0x17dd,
	0x193a, 0x1a17, 0x1a75, 0x1a76, 0x1a77, 0x1a78, 0x1a79, 0x1a7a, 0x1a7b, 0x1a7c,
	0x1b6b, 0x1b6d, 0x1b6e, 0x1b6f, 0x1b70, 0x1b71, 0x1b72, 0x1b73, 0x1cd0, 0x1cd1,
	0x1cd2, 0x1cda, 0x1cdb, 0x1ce0, 0x1dc0, 0x1dc1, 0x1dc3, 0x1dc4, 0x1dc5, 0x1dc6,
	0x1dc7, 0x1dc8, 0x1dc9, 0x1dcb, 0x1dcc, 0x1dd1, 0x1dd2, 0x1dd3, 0x1dd4, 0x1dd5,
	0x1dd6, 0x1dd7, 0x1dd8, 0x1dd9, 0x1dda, 0x1ddb, 0x1ddc, 0x1ddd, 0x1dde, 0x1ddf,
	0x1de0, 0x1de1, 0x1de2, 0x1de3, 0x1de4, 0x1de5, 0x1de6, 0x1dfe, 0x20d0, 0x20d1,
	0x20d4, 0x20d5, 0x20d6, 0x20d7, 0x20db, 0x20dc, 0x20e1, 0x20e7, 0x20e9, 0x20f0,
	0x2cef, 0x2cf0, 0x2cf1, 0x2de0, 0x2de1, 0x2de2, 0x2de3, 0x2de4, 0x2de5, 0x2de6,
	0x2de7, 0x2de8, 0x2de9, 0x2dea, 0x2deb, 0x2dec, 0x2ded, 0x2dee, 0x2def, 0x2df0,
	0x2df1, 0x2df2, 0x2df3, 0x2df4, 0x2df5, 0x2df6, 0x2df7, 0x2df8, 0x2df9, 0x2dfa,
	0x2dfb, 0x2dfc, 0x2dfd, 0x2dfe, 0x2dff, 0xa66f, 0xa67c, 0xa67d, 0xa6f0, 0xa6f1,
	0xa8e0, 0xa8e1, 0xa8e2, 0xa8e3, 0xa8e4, 0xa8e5, 0xa8e6, 0xa8e7, 0xa8e8, 0xa8e9,
	0xa8ea, 0xa8eb, 0xa8ec, 0xa8ed, 0xa8ee, 0xa8ef, 0xa8f0, 0xa8f1, 0xaab0, 0xaab2,
	0xaab3, 0xaab7, 0xaab8, 0xaabe, 0xaabf, 0xaac1, 0xfe20, 0xfe21, 0xfe22, 0xfe23,
	0xfe24, 0xfe25, 0xfe26, 0x10a0f, 0x10a38, 0x1d185, 0x1d186, 0x1d187, 0x1d188, 0x1d189,
	0x1d1aa, 0x1d1ab, 0x1d1ac, 0x1d1ad, 0x1d242, 0x1d243, 0x1d244,
}) do
	table.insert(DIACRITICS, vim.fn.nr2char(codepoint, 1))
end

local CSI_TILDE_KEYS = {
	["1"] = "home",
	["2"] = "insert",
	["3"] = "delete",
	["4"] = "end",
	["5"] = "pageup",
	["6"] = "pagedown",
	["7"] = "home",
	["8"] = "end",
	["11"] = "f1",
	["12"] = "f2",
	["13"] = "f3",
	["14"] = "f4",
	["15"] = "f5",
	["17"] = "f6",
	["18"] = "f7",
	["19"] = "f8",
	["20"] = "f9",
	["21"] = "f10",
	["23"] = "f11",
	["24"] = "f12",
}

local CSI_LETTER_KEYS = {
	A = "up",
	B = "down",
	C = "right",
	D = "left",
	H = "home",
	F = "end",
	P = "f1",
	Q = "f2",
	R = "f3",
	S = "f4",
}

local CONTROL_PUNCTUATION = { [0] = " ", [28] = "\\", [29] = "]", [30] = "^", [31] = "_" }

local PASTE_END = "\27[201~"

local M = {}

-- The one open preview window, or nil.
local view = nil

local function log(text)
	local file = io.open(LOG, "a")
	if not file then
		return
	end
	file:write(os.date("%H:%M:%S "), text, "\n")
	file:close()
end

local function no_mods()
	return { shift = false, alt = false, ctrl = false, super = false }
end

-- xterm encodes modifiers as 1 + bitmask: 1 shift, 2 alt, 4 ctrl, 8 super.
local function mods_from_param(param)
	local mask = (tonumber(param) or 1) - 1
	return {
		shift = bit.band(mask, 1) ~= 0,
		alt = bit.band(mask, 2) ~= 0,
		ctrl = bit.band(mask, 4) ~= 0,
		super = bit.band(mask, 8) ~= 0,
	}
end

local function is_tty(path)
	if not path then
		return false
	end
	return vim.startswith(path, "/dev/pts/") or vim.startswith(path, "/dev/tty")
end

-- The terminal the Neovim UI draws to.
-- Since Neovim 0.10 the UI is the parent process of this one, so its descriptors are checked first.
local function find_tty()
	for _, pid in ipairs({ uv.os_getppid(), uv.os_getpid() }) do
		for fd = 0, 2 do
			local link = uv.fs_readlink(string.format("/proc/%d/fd/%d", pid, fd))
			if is_tty(link) then
				return link
			end
		end
	end
	return nil
end

-- Pixel size of one terminal cell, read from the tty's window size.
local function cell_size(tty)
	local fd = uv.fs_open(tty, O_RDONLY_NOCTTY_NONBLOCK, 0)
	if not fd then
		return DEFAULT_CELL
	end
	local size = ffi.new("struct html_preview_winsize")
	local result = ffi.C.ioctl(fd, TIOCGWINSZ, size)
	uv.fs_close(fd)
	if result ~= 0 or size.ws_xpixel == 0 or size.ws_col == 0 or size.ws_row == 0 then
		return DEFAULT_CELL
	end
	return { math.floor(size.ws_xpixel / size.ws_col), math.floor(size.ws_ypixel / size.ws_row) }
end

local function rgba(color)
	return { bit.band(bit.rshift(color, 16), 255), bit.band(bit.rshift(color, 8), 255), bit.band(color, 255), 255 }
end

local function editor_colors()
	local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
	local colors = {}
	if normal.fg then
		colors.foreground = rgba(normal.fg)
	end
	if normal.bg then
		colors.background = rgba(normal.bg)
	end
	return colors
end

local function send(message)
	if not view or not view.conn or view.conn:is_closing() then
		return
	end
	view.conn:write(vim.json.encode(message) .. "\n")
end

local function window_size()
	return {
		cols = vim.api.nvim_win_get_width(view.win),
		rows = vim.api.nvim_win_get_height(view.win),
	}
end

local function size_message(kind)
	local size = window_size()
	view.size = size
	return {
		type = kind,
		cols = size.cols,
		rows = size.rows,
		width = size.cols * view.cell[1],
		height = size.rows * view.cell[2],
		cell = view.cell,
	}
end

-- Fills the window with placeholder cells for the image the browser placed.
local function draw()
	if not view or not view.grid or not vim.api.nvim_buf_is_valid(view.buf) then
		return
	end
	local cols = math.min(view.grid.cols, view.size.cols, #DIACRITICS)
	local rows = math.min(view.grid.rows, view.size.rows, #DIACRITICS)
	local id = view.grid.imageId
	local color = string.format(
		"\27[38;2;%d;%d;%dm",
		bit.band(bit.rshift(id, 16), 255),
		bit.band(bit.rshift(id, 8), 255),
		bit.band(id, 255)
	)
	-- 3J also clears the scrollback: a resize re-wraps the old rows into it, and it would show above the page
	local out = { "\27[?25l\27[0m\27[H\27[2J\27[3J" }
	for row = 1, rows do
		local cells = {}
		for col = 1, cols do
			cells[col] = PLACEHOLDER .. DIACRITICS[row] .. DIACRITICS[col]
		end
		table.insert(out, string.format("\27[%d;1H", row) .. color .. table.concat(cells))
	end
	table.insert(out, "\27[39m")
	vim.api.nvim_chan_send(view.chan, table.concat(out))
end

-- Renaming a buffer leaves its old name behind as an empty listed buffer (a stray tab per page
-- title). Wipe every preview:// buffer that isn't the live preview.
local function wipe_stale(keep)
	for _, b in ipairs(vim.api.nvim_list_bufs()) do
		if b ~= keep and vim.api.nvim_buf_get_name(b):find("^preview://") and vim.bo[b].buftype == "" then
			pcall(vim.api.nvim_buf_delete, b, { force = true })
		end
	end
end

local function set_title(text)
	view.title = text
	pcall(vim.api.nvim_buf_set_name, view.buf, "preview://" .. text)
	wipe_stale(view.buf)
	if vim.api.nvim_win_is_valid(view.win) then
		local escaped = text:gsub("%%", "%%%%")
		vim.wo[view.win].statusline = " Preview: " .. escaped
	end
end

local function handle_message(line)
	local ok, message = pcall(vim.json.decode, line)
	if not ok or type(message) ~= "table" or not view then
		return
	end
	if message.type == "join" or message.type == "placed" then
		log("browser: " .. line)
	end
	if message.type == "join" then
		local init = size_message("init")
		init.imageId = view.image_id
		init.transport = "file"
		init.focused = vim.api.nvim_get_current_win() == view.win
		init.colors = editor_colors()
		send(init)
	elseif message.type == "placed" then
		view.grid = message
		draw()
	elseif message.type == "title" and type(message.text) == "string" then
		set_title(message.text)
	elseif message.type == "clipboard" and type(message.text) == "string" then
		vim.fn.setreg("+", message.text)
	end
end

local function key(name, text, mods)
	send({ type = "key", key = name, kind = "press", text = text, mods = mods or no_mods() })
end

local function mouse(sequence)
	local button, x, y, kind = sequence:match("^\27%[<(%d+);(%d+);(%d+)([Mm])$")
	if not button then
		return
	end
	local b = tonumber(button)
	local px = (tonumber(x) - 1) * view.cell[1] + math.floor(view.cell[1] / 2)
	local py = (tonumber(y) - 1) * view.cell[2] + math.floor(view.cell[2] / 2)
	local mods = {
		shift = bit.band(b, 4) ~= 0,
		alt = bit.band(b, 8) ~= 0,
		ctrl = bit.band(b, 16) ~= 0,
		super = false,
	}
	local action = kind == "M" and "down" or "up"
	local pressed = ({ "left", "middle", "right", "none" })[bit.band(b, 3) + 1]
	if bit.band(b, 64) ~= 0 then
		action = ({ "scrollup", "scrolldown", "scrollleft", "scrollright" })[bit.band(b, 3) + 1]
		pressed = "none"
	elseif bit.band(b, 32) ~= 0 then
		action = "move"
	end
	send({ type = "mouse", kind = action, button = pressed, mods = mods, x = px, y = py })
end

local function csi(sequence)
	if vim.startswith(sequence, "\27[<") then
		mouse(sequence)
		return
	end
	local body = sequence:sub(3, -2)
	local final = sequence:sub(-1)
	local params = vim.split(body, ";", { plain = true })
	if final == "~" then
		local name = CSI_TILDE_KEYS[params[1]]
		if name then
			key(name, nil, mods_from_param(params[2]))
		end
		return
	end
	if final == "Z" then
		key("tab", nil, { shift = true, alt = false, ctrl = false, super = false })
		return
	end
	local name = CSI_LETTER_KEYS[final]
	if name then
		key(name, nil, mods_from_param(params[2]))
	end
end

local function utf8_length(lead)
	if lead < 0x80 then
		return 1
	end
	if lead < 0xE0 then
		return 2
	end
	if lead < 0xF0 then
		return 3
	end
	return 4
end

local function is_upper(char)
	return char:upper() == char and char:lower() ~= char
end

-- Turns raw bytes typed into the window into browser key, mouse and paste events.
local function handle_input(data)
	local buffer = view.input .. data
	while #buffer > 0 do
		local byte = buffer:byte(1)
		if vim.startswith(buffer, "\27[200~") then
			local stop = buffer:find(PASTE_END, 1, true)
			if not stop then
				break
			end
			send({ type = "paste", text = buffer:sub(7, stop - 1) })
			buffer = buffer:sub(stop + #PASTE_END)
		elseif byte == 27 and #buffer == 1 then
			key("escape")
			buffer = ""
		elseif byte == 27 and buffer:sub(2, 2) == "[" then
			local stop = buffer:find("[\64-\126]", 3)
			if not stop then
				break
			end
			csi(buffer:sub(1, stop))
			buffer = buffer:sub(stop + 1)
		elseif byte == 27 and buffer:sub(2, 2) == "O" and #buffer >= 3 then
			local name = CSI_LETTER_KEYS[buffer:sub(3, 3)]
			if name then
				key(name)
			end
			buffer = buffer:sub(4)
		elseif byte == 27 then
			local length = utf8_length(buffer:byte(2))
			local char = buffer:sub(2, 1 + length)
			key(char, nil, { shift = is_upper(char), alt = true, ctrl = false, super = false })
			buffer = buffer:sub(2 + length)
		elseif byte == 13 then
			key("enter")
			buffer = buffer:sub(2)
		elseif byte == 127 or byte == 8 then
			key("backspace")
			buffer = buffer:sub(2)
		elseif byte == 9 then
			key("tab")
			buffer = buffer:sub(2)
		elseif byte >= 1 and byte <= 26 then
			key(string.char(byte + 96), nil, { shift = false, alt = false, ctrl = true, super = false })
			buffer = buffer:sub(2)
		elseif CONTROL_PUNCTUATION[byte] then
			key(CONTROL_PUNCTUATION[byte], nil, { shift = false, alt = false, ctrl = true, super = false })
			buffer = buffer:sub(2)
		else
			local length = utf8_length(byte)
			local char = buffer:sub(1, length)
			key(char, char, { shift = is_upper(char), alt = false, ctrl = false, super = false })
			buffer = buffer:sub(length + 1)
		end
	end
	view.input = buffer
end

local function listen(socket_path)
	pcall(uv.fs_unlink, socket_path)
	local server = uv.new_pipe(false)
	local ok, err = server:bind(socket_path)
	if not ok then
		return nil, err
	end
	server:listen(1, function()
		local conn = uv.new_pipe(false)
		server:accept(conn)
		local pending = ""
		conn:read_start(function(read_err, chunk)
			if read_err or not chunk then
				conn:close()
				return
			end
			pending = pending .. chunk
			local lines = {}
			local stop = pending:find("\n", 1, true)
			while stop do
				table.insert(lines, pending:sub(1, stop - 1))
				pending = pending:sub(stop + 1)
				stop = pending:find("\n", 1, true)
			end
			vim.schedule(function()
				for _, line in ipairs(lines) do
					handle_message(line)
				end
			end)
		end)
		vim.schedule(function()
			if view then
				view.conn = conn
			end
		end)
	end)
	return server
end

local function create_window()
	local previous = vim.api.nvim_get_current_win()
	vim.cmd("botright vsplit")
	local win = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_win_set_buf(win, buf)
	local chan = vim.api.nvim_open_term(buf, {
		on_input = function(_, _, _, data)
			if view then
				handle_input(data)
			end
		end,
	})
	vim.bo[buf].scrollback = 1
	-- Ctrl+= and Ctrl+0 have no plain terminal encoding, so they never reach on_input. Neovim still
	-- sees them (kitty keyboard protocol), so forward them as the browser's zoom in / out / reset.
	local ctrl = { shift = false, alt = false, ctrl = true, super = false }
	for lhs, name in pairs({ ["<C-=>"] = "=", ["<C-+>"] = "=", ["<C-->"] = "-", ["<C-0>"] = "0" }) do
		vim.keymap.set("t", lhs, function()
			key(name, nil, ctrl)
		end, { buffer = buf, desc = "Browser zoom " .. name })
	end
	pcall(vim.api.nvim_buf_set_name, buf, "preview://loading")
	local wo = vim.wo[win]
	wo.number = false
	wo.relativenumber = false
	wo.signcolumn = "no"
	wo.foldcolumn = "0"
	wo.statuscolumn = ""
	wo.cursorline = false
	wo.cursorcolumn = false
	wo.colorcolumn = ""
	wo.list = false
	wo.spell = false
	wo.wrap = false
	wo.sidescrolloff = 0
	wo.scrolloff = 0
	wo.winfixbuf = true
	wo.statusline = " Preview: loading"
	-- Mouse tracking with SGR coordinates and bracketed paste, so Neovim forwards both to on_input.
	vim.api.nvim_chan_send(chan, "\27[?1003h\27[?1006h\27[?2004h\27[?25l")
	vim.api.nvim_set_current_win(previous)
	return win, buf, chan
end

-- The wheel over the browser while another window has focus: Neovim would scroll the browser's
-- window, sliding the image out of place. Scroll the page instead, like any desktop app does for
-- whatever is under the pointer, and scroll other windows as usual.
local WHEEL = {
	["<ScrollWheelUp>"] = "scrollup",
	["<ScrollWheelDown>"] = "scrolldown",
	["<ScrollWheelLeft>"] = "scrollleft",
	["<ScrollWheelRight>"] = "scrollright",
}
local wheel_mapped = false

local function map_wheel()
	if wheel_mapped then
		return
	end
	wheel_mapped = true
	for lhs, kind in pairs(WHEEL) do
		vim.keymap.set({ "n", "v", "i" }, lhs, function()
			local pos = vim.fn.getmousepos()
			if not view or pos.winid ~= view.win then
				return vim.keycode(lhs)
			end
			local x = (pos.wincol - 1) * view.cell[1] + math.floor(view.cell[1] / 2)
			local y = (pos.winrow - 1) * view.cell[2] + math.floor(view.cell[2] / 2)
			send({ type = "mouse", kind = kind, button = "none", mods = no_mods(), x = x, y = y })
			return ""
		end, { expr = true, desc = "Scroll the window under the mouse (the page, over the browser)" })
	end
end

local function watch(group)
	map_wheel()
	-- The image fills the terminal's screen, the last lines of the buffer: keep exactly those in view
	vim.api.nvim_create_autocmd("WinScrolled", {
		group = group,
		pattern = tostring(view.win),
		callback = function()
			if view and vim.api.nvim_win_is_valid(view.win) then
				vim.api.nvim_win_call(view.win, function()
					local v = vim.fn.winsaveview()
					local top = math.max(1, vim.fn.line("$") - vim.api.nvim_win_get_height(0) + 1)
					if v.topline ~= top or v.leftcol ~= 0 then
						vim.fn.winrestview({ topline = top, leftcol = 0 })
					end
				end)
			end
		end,
	})
	vim.api.nvim_create_autocmd("WinResized", {
		group = group,
		callback = function()
			if not view or not vim.api.nvim_win_is_valid(view.win) then
				return
			end
			view.cell = cell_size(view.tty)
			local size = window_size()
			if size.cols == view.size.cols and size.rows == view.size.rows then
				return
			end
			-- Redraw the old frame clipped to the new size now, so nothing tears while dragging, and
			-- send the size once the drag pauses: one re-render instead of one per step
			view.size = size
			draw()
			view.resize_timer = view.resize_timer or uv.new_timer()
			view.resize_timer:stop()
			view.resize_timer:start(60, 0, vim.schedule_wrap(function()
				if view and vim.api.nvim_win_is_valid(view.win) then
					send(size_message("size"))
				end
			end))
		end,
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = group,
		buffer = view.buf,
		callback = function()
			vim.cmd.startinsert()
		end,
	})
	vim.api.nvim_create_autocmd({ "WinEnter", "WinLeave" }, {
		group = group,
		buffer = view.buf,
		callback = function(event)
			send({ type = "focus", focused = event.event == "WinEnter" })
		end,
	})
	vim.api.nvim_create_autocmd("WinClosed", {
		group = group,
		pattern = tostring(view.win),
		callback = function()
			vim.schedule(M.close)
		end,
	})
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = group,
		callback = M.close,
	})
end

function M.is_open()
	return view ~= nil
end

function M.close()
	if not view then
		return
	end
	local closing = view
	view = nil
	if closing.resize_timer then
		closing.resize_timer:stop()
		closing.resize_timer:close()
	end
	pcall(vim.api.nvim_del_augroup_by_id, closing.group)
	if closing.process then
		pcall(closing.process.kill, closing.process, 15)
	end
	if closing.conn and not closing.conn:is_closing() then
		closing.conn:close()
	end
	if not closing.server:is_closing() then
		closing.server:close()
	end
	pcall(uv.fs_unlink, closing.socket)
	if vim.api.nvim_win_is_valid(closing.win) and #vim.api.nvim_list_wins() > 1 then
		pcall(vim.api.nvim_win_close, closing.win, true)
	end
	if vim.api.nvim_buf_is_valid(closing.buf) then
		pcall(vim.api.nvim_buf_delete, closing.buf, { force = true })
	end
	wipe_stale(nil)
end

local function exit_handler(token)
	return function(result)
		vim.schedule(function()
			if not view or view.token ~= token then
				return
			end
			M.close()
			if result.code ~= 0 then
				vim.notify(
					"HTML preview: terminal-browser exited with code " .. result.code .. ", see " .. LOG,
					vim.log.levels.ERROR
				)
			end
		end)
	end
end

-- Opens url in a split on the right.
function M.open(url)
	M.close()
	if vim.fn.executable("terminal-browser") == 0 then
		vim.notify("HTML preview: terminal-browser is not on PATH", vim.log.levels.ERROR)
		return
	end
	if not vim.o.termguicolors then
		vim.notify("HTML preview: needs 'termguicolors' on to address the image", vim.log.levels.ERROR)
		return
	end
	local tty = find_tty()
	if not tty then
		vim.notify("HTML preview: could not find the terminal Neovim is drawing to", vim.log.levels.ERROR)
		return
	end

	local socket = vim.fn.stdpath("run") .. "/html-preview-" .. uv.os_getpid() .. ".sock"
	local server, err = listen(socket)
	if not server then
		vim.notify("HTML preview: could not listen on " .. socket .. ": " .. tostring(err), vim.log.levels.ERROR)
		return
	end

	local win, buf, chan = create_window()
	view = {
		win = win,
		buf = buf,
		chan = chan,
		tty = tty,
		cell = cell_size(tty),
		server = server,
		socket = socket,
		image_id = math.random(0x400000, 0xFFFFFF),
		input = "",
		token = {},
		size = { cols = 0, rows = 0 },
		group = vim.api.nvim_create_augroup("HtmlPreviewEmbed", { clear = true }),
	}
	view.size = window_size()
	watch(view.group)

	local env = vim.fn.environ()
	env.PIXEL_PANE = nil
	env.PIXEL_EMBED = socket
	env.PIXEL_TTY = tty
	env.DO_NOT_TRACK = "1"
	log("open " .. url .. " tty=" .. tty .. " cell=" .. view.cell[1] .. "x" .. view.cell[2])
	local ok, process = pcall(vim.system, { "terminal-browser", "open", url }, {
		env = env,
		clear_env = true,
		stdin = false,
		stdout = false,
		stderr = function(_, data)
			if data then
				log(vim.trim(data))
			end
		end,
	}, exit_handler(view.token))
	if not ok then
		M.close()
		vim.notify("HTML preview: could not start terminal-browser: " .. tostring(process), vim.log.levels.ERROR)
		return
	end
	view.process = process
end

return M
