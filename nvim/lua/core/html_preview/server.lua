-- A static file server with live reload, rooted at a project folder.
-- Serving the folder instead of file:// keeps root paths, ES modules and fetch() working.
-- HTML responses get a small script that reloads the page when reload() is called.

local uv = vim.uv
local markdown = require("core.html_preview.markdown")

local M = {}

local RELOAD_PATH = "/__preview_reload"
local RELOAD_SCRIPT = "<script>new EventSource('"
	.. RELOAD_PATH
	.. "').onmessage = () => location.reload();</script>"

local MIME = {
	html = "text/html; charset=utf-8",
	htm = "text/html; charset=utf-8",
	css = "text/css; charset=utf-8",
	js = "text/javascript; charset=utf-8",
	mjs = "text/javascript; charset=utf-8",
	json = "application/json",
	map = "application/json",
	svg = "image/svg+xml",
	png = "image/png",
	jpg = "image/jpeg",
	jpeg = "image/jpeg",
	gif = "image/gif",
	webp = "image/webp",
	avif = "image/avif",
	ico = "image/x-icon",
	woff = "font/woff",
	woff2 = "font/woff2",
	ttf = "font/ttf",
	otf = "font/otf",
	mp4 = "video/mp4",
	webm = "video/webm",
	mp3 = "audio/mpeg",
	wav = "audio/wav",
	wasm = "application/wasm",
	txt = "text/plain; charset=utf-8",
	xml = "application/xml",
	pdf = "application/pdf",
}

local function extension(path)
	local ext = path:match("%.([%w]+)$")
	if not ext then
		return ""
	end
	return ext:lower()
end

local function read_file(path)
	local fd = uv.fs_open(path, "r", 438)
	if not fd then
		return nil
	end
	local stat = uv.fs_fstat(fd)
	local data = stat and uv.fs_read(fd, stat.size, 0)
	uv.fs_close(fd)
	return data
end

local function url_decode(text)
	local decoded = text:gsub("%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end)
	return decoded
end

local function inject_reload(html)
	local close = html:find("</body>", 1, true)
	if close then
		return html:sub(1, close - 1) .. RELOAD_SCRIPT .. html:sub(close)
	end
	return html .. RELOAD_SCRIPT
end

local function respond(client, status, content_type, body)
	local head = table.concat({
		"HTTP/1.1 " .. status,
		"Content-Type: " .. content_type,
		"Content-Length: " .. #body,
		"Cache-Control: no-store",
		"Connection: close",
		"",
		"",
	}, "\r\n")
	client:write(head .. body, function()
		client:close()
	end)
end

-- Maps a request path to a file inside root, or nil when it is missing or escapes root.
local function resolve(root, request_path)
	local target = root .. url_decode(request_path)
	local stat = uv.fs_stat(target)
	if stat and stat.type == "directory" then
		target = target:gsub("/$", "") .. "/index.html"
	end
	local real = uv.fs_realpath(target)
	if not real then
		return nil
	end
	if real ~= root and real:sub(1, #root + 1) ~= root .. "/" then
		return nil
	end
	return real
end

function M.url_encode_path(path)
	local encoded = path:gsub("[^%w%-%._~/]", function(char)
		return string.format("%%%02X", char:byte())
	end)
	return encoded
end

-- True when path is root itself or inside it.
function M.contains(root, path)
	return path == root or path:sub(1, #root + 1) == root .. "/"
end

-- Starts a server for root on a free localhost port.
-- Returns { root, port, reload(), close() }.
function M.start(root)
	local self = { root = root, clients = {} }

	local function serve(client, request_path)
		if request_path == RELOAD_PATH then
			client:write("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\n\r\n")
			table.insert(self.clients, client)
			return
		end

		if vim.startswith(request_path, markdown.ASSET_PREFIX) then
			local name = request_path:sub(#markdown.ASSET_PREFIX + 1)
			local asset = markdown.asset_path(name)
			local data = asset and read_file(asset)
			if not data then
				respond(client, "404 Not Found", MIME.txt, "Asset not downloaded: " .. name)
				return
			end
			respond(client, "200 OK", MIME[extension(name)] or "application/octet-stream", data)
			return
		end

		local path = resolve(root, request_path)
		local body = path and read_file(path)
		if not body then
			respond(client, "404 Not Found", MIME.txt, "Not found: " .. request_path)
			return
		end

		local ext = extension(path)
		if markdown.is_markdown(ext) then
			markdown.render(path, function(status, html)
				respond(client, status, MIME.html, inject_reload(html))
			end)
			return
		end
		if ext == "html" or ext == "htm" then
			body = inject_reload(body)
		end
		respond(client, "200 OK", MIME[ext] or "application/octet-stream", body)
	end

	local server = uv.new_tcp()
	server:bind("127.0.0.1", 0)
	server:listen(128, function(err)
		if err then
			return
		end
		local client = uv.new_tcp()
		server:accept(client)
		local buffer = ""
		client:read_start(function(read_err, chunk)
			if read_err or not chunk then
				client:close()
				return
			end
			buffer = buffer .. chunk
			if not buffer:find("\r\n\r\n", 1, true) then
				return
			end
			client:read_stop()
			local target = buffer:match("^%u+ (%S+) HTTP") or "/"
			serve(client, target:match("^[^?#]*"))
		end)
	end)
	self.port = server:getsockname().port

	function self.reload()
		local open = {}
		for _, client in ipairs(self.clients) do
			if not client:is_closing() then
				client:write("data: reload\n\n")
				table.insert(open, client)
			end
		end
		self.clients = open
	end

	function self.close()
		for _, client in ipairs(self.clients) do
			if not client:is_closing() then
				client:close()
			end
		end
		self.clients = {}
		if not server:is_closing() then
			server:close()
		end
	end

	function self.url_for(file)
		return "http://127.0.0.1:" .. self.port .. M.url_encode_path(file:sub(#root + 1))
	end

	return self
end

return M
