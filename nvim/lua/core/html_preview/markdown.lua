-- Renders Markdown the way GitHub shows it, without sending anything to GitHub.
-- pandoc turns GitHub-flavored Markdown into HTML on this machine.
-- GitHub's stylesheet, highlight.js with GitHub's colors, Mermaid and the alert icons are downloaded once and served locally.

local uv = vim.uv

local M = {}

M.ASSET_PREFIX = "/__preview_assets/"
M.ASSET_DIR = vim.fn.stdpath("data") .. "/html-preview/assets"

local CDN = "https://cdn.jsdelivr.net/npm/"

local ASSETS = {
	["github-markdown.css"] = CDN .. "github-markdown-css@5.8.1/github-markdown.css",
	["highlight.min.js"] = CDN .. "@highlightjs/cdn-assets@11.11.1/highlight.min.js",
	["hljs-github.css"] = CDN .. "@highlightjs/cdn-assets@11.11.1/styles/github.min.css",
	["hljs-github-dark.css"] = CDN .. "@highlightjs/cdn-assets@11.11.1/styles/github-dark.min.css",
	["mermaid.min.js"] = CDN .. "mermaid@11.4.1/dist/mermaid.min.js",
	["note.svg"] = CDN .. "@primer/octicons@19.15.0/build/svg/info-16.svg",
	["tip.svg"] = CDN .. "@primer/octicons@19.15.0/build/svg/light-bulb-16.svg",
	["important.svg"] = CDN .. "@primer/octicons@19.15.0/build/svg/report-16.svg",
	["warning.svg"] = CDN .. "@primer/octicons@19.15.0/build/svg/alert-16.svg",
	["caution.svg"] = CDN .. "@primer/octicons@19.15.0/build/svg/stop-16.svg",
}

local ALERT_KINDS = { "note", "tip", "important", "warning", "caution" }

-- Rewrites pandoc's output into GitHub's markup, then highlights code and draws Mermaid diagrams.
local CLIENT_SCRIPT = [[
<script>
const icons = JSON.parse(document.getElementById("alert-icons").textContent);
for (const kind of Object.keys(icons)) {
  for (const alert of document.querySelectorAll(`.markdown-body div.${kind}`)) {
    const title = alert.querySelector(":scope > .title");
    if (!title) continue;
    alert.className = `markdown-alert markdown-alert-${kind}`;
    const heading = document.createElement("p");
    heading.className = "markdown-alert-title";
    heading.innerHTML = icons[kind] + title.textContent.trim();
    title.replaceWith(heading);
  }
}
for (const list of document.querySelectorAll("ul.task-list")) {
  list.classList.add("contains-task-list");
  for (const item of list.querySelectorAll(":scope > li")) {
    item.classList.add("task-list-item");
    const box = item.querySelector("input[type=checkbox]");
    if (box) {
      box.classList.add("task-list-item-checkbox");
      box.disabled = true;
    }
  }
}
for (const code of document.querySelectorAll("pre > code")) {
  const pre = code.parentElement;
  if (pre.classList.contains("mermaid")) continue;
  const lang = pre.classList[0];
  if (!lang || !window.hljs || !hljs.getLanguage(lang)) continue;
  code.classList.add("language-" + lang);
  hljs.highlightElement(code);
}
const diagrams = [...document.querySelectorAll("pre.mermaid")];
for (const pre of diagrams) pre.textContent = pre.textContent;
if (window.mermaid && diagrams.length) {
  const dark = matchMedia("(prefers-color-scheme: dark)").matches;
  mermaid.initialize({ startOnLoad: false, theme: dark ? "dark" : "default" });
  mermaid.run({ nodes: diagrams });
}
</script>
]]

local STYLE = [[
<style>
body { margin: 0; background: #ffffff; }
@media (prefers-color-scheme: dark) { body { background: #0d1117; } }
.markdown-body { box-sizing: border-box; min-width: 200px; max-width: 980px; margin: 0 auto; padding: 45px; }
@media (max-width: 767px) { .markdown-body { padding: 15px; } }
.markdown-body pre code.hljs { background: transparent; padding: 0; }
.markdown-body pre.mermaid { background: transparent; text-align: center; }
.markdown-alert-title svg { margin-right: 8px; fill: currentColor; }
</style>
]]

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

local function escape_html(text)
	local escaped = text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
	return escaped
end

local function alert_icons_json()
	local icons = {}
	for _, kind in ipairs(ALERT_KINDS) do
		icons[kind] = read_file(M.ASSET_DIR .. "/" .. kind .. ".svg") or ""
	end
	-- "</" would end the surrounding script tag early.
	local json = vim.json.encode(icons):gsub("</", "<\\/")
	return json
end

local function page(title, body)
	local asset = M.ASSET_PREFIX
	return table.concat({
		"<!doctype html><html><head><meta charset=\"utf-8\">",
		"<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
		"<title>" .. escape_html(title) .. "</title>",
		"<link rel=\"stylesheet\" href=\"" .. asset .. "github-markdown.css\">",
		"<link rel=\"stylesheet\" href=\"" .. asset .. "hljs-github.css\" media=\"(prefers-color-scheme: light)\">",
		"<link rel=\"stylesheet\" href=\"" .. asset .. "hljs-github-dark.css\" media=\"(prefers-color-scheme: dark)\">",
		STYLE,
		"</head><body><article class=\"markdown-body\">",
		body,
		"</article>",
		"<script type=\"application/json\" id=\"alert-icons\">" .. alert_icons_json() .. "</script>",
		"<script src=\"" .. asset .. "highlight.min.js\"></script>",
		"<script src=\"" .. asset .. "mermaid.min.js\"></script>",
		CLIENT_SCRIPT,
		"</body></html>",
	}, "\n")
end

function M.is_markdown(ext)
	return ext == "md" or ext == "markdown" or ext == "mdown" or ext == "mkd"
end

-- Path of a downloaded asset, or nil when the name is not one of ours.
function M.asset_path(name)
	if not ASSETS[name] then
		return nil
	end
	return M.ASSET_DIR .. "/" .. name
end

-- Downloads any missing assets in the background.
-- The preview still renders without them, just without GitHub's styling.
function M.install_assets(on_done)
	vim.fn.mkdir(M.ASSET_DIR, "p")
	local missing = {}
	for name, url in pairs(ASSETS) do
		if not uv.fs_stat(M.ASSET_DIR .. "/" .. name) then
			table.insert(missing, { name = name, url = url })
		end
	end
	if #missing == 0 then
		return
	end
	local remaining = #missing
	local failed = {}
	for _, asset in ipairs(missing) do
		local target = M.ASSET_DIR .. "/" .. asset.name
		vim.system({ "curl", "-fsSL", "-m", "60", "-o", target .. ".part", asset.url }, {}, function(result)
			if result.code == 0 then
				uv.fs_rename(target .. ".part", target)
			else
				pcall(uv.fs_unlink, target .. ".part")
				table.insert(failed, asset.name)
			end
			remaining = remaining - 1
			if remaining == 0 and on_done then
				vim.schedule(function()
					on_done(failed)
				end)
			end
		end)
	end
end

-- Renders the Markdown file at path and calls done(status, html).
-- Safe to call from libuv callbacks.
function M.render(path, done)
	local title = vim.fs.basename(path)
	vim.system({ "pandoc", "--from=gfm", "--to=html5", "--mathml", "--no-highlight", path }, { text = true }, function(result)
		if result.code ~= 0 then
			done("500 Internal Server Error", page(title, "<pre>" .. escape_html(result.stderr or "") .. "</pre>"))
			return
		end
		done("200 OK", page(title, result.stdout))
	end)
end

return M
