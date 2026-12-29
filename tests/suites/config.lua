-- Downloads the bundled plugins, so it needs a network connection.
local T = ...
T.write(T.root .. "/main.lua", { "local value = 1", "return value" })
T.write(T.root .. "/lib/needle.lua", { "return 'found it'" })
local tab = T.open(true)
local view = tab.view
T.ex(view, "edit main.lua")
T.wait("the file", function() return T.state(view).path == T.root .. "/main.lua" end)
T.wait("line numbers and text", function() return T.screen(view):find("local value = 1", 1, true) end)
local messages = T.lua("return vim.fn.execute('messages')")
assert(messages:find("Installing plugins", 1, true), "The messages are really those of the editor")
assert(not messages:find("[Ee]rror") and not messages:find("E%d+:"), messages)
T.pass("the bundled configuration starts without errors")

local marks = T.lua([[vim.cmd("normal! yy")
  return vim.inspect(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true }))]])
assert(marks:find("IncSearch", 1, true), "Copied text lights up: " .. marks)
messages = T.lua("return vim.fn.execute('messages')")
assert(not messages:find("deprecated", 1, true), messages)
T.pass("copied text lights up, without a warning")

T.wait("a Lua icon in the title", function() return T.title(view) == "\u{f08b1} main.lua" end)
T.ex(view, "edit tool | setfiletype sh")
T.wait("an icon by file type", function() return T.title(view) == "\u{e691} tool" end)
T.ex(view, "edit main.lua")
T.wait("the Lua icon again", function() return T.title(view) == "\u{f08b1} main.lua" end)
T.pass("titles show the icon of the file")

-- Rex draws a number in its theme. The capture shows which number it uses.
local function html(id) return T.cli("capture", "-s", T.sid, "-b", id or view, "--format=html") end
local function uses(number, id)
  T.wait("color " .. number, function() return html(id):find(("palette-%d);"):format(number), 1, true) end)
end
uses(5) -- keywords
uses(234) -- the line of the cursor
uses(237, tab.tree)
assert(not html():find("rgb(", 1, true), "Only colors of the theme: " .. (html():match("rgb%b()") or ""))
for _, id in ipairs({ view, tab.tree }) do T.call(id, "set_theme", { background = "#ffffff", foreground = "#202020", scheme = "light" }) end
uses(253)
uses(250, tab.tree)
assert(not html():find("palette-234);", 1, true), "No dark shades in a light theme")
T.pass("the editor and the tree use the Rex theme, light or dark")
T.ex(view, "colorscheme habamax")
T.wait("its own colors", function() return html():find("rgb(", 1, true) end)
T.ex(view, "colorscheme rex")
T.wait("the theme again", function() return not html():find("rgb(", 1, true) end)
T.pass("other color schemes bring their own colors")

T.key(view, "space", "f", "f")
local layer = T.new_block("nvim.view", { view }, 100, 30)
T.wait("the picker", function() return T.screen(layer):find("needle.lua", 1, true) end, 10000)
local _, window = T.focused()
assert(vim.json.encode(window):find("floating", 1, true), "The picker is in a floating pane")
T.type(layer, "needle")
T.wait("the preview", function() return T.screen(layer):find("found it", 1, true) end)
T.key(layer, "enter")
T.wait("the choice in the original pane", function() return T.state(view).path == T.root .. "/lib/needle.lua" end)
T.wait("the floating pane to close", function() return #T.blocks("nvim.view") == 1 end)
T.wait("focus on the pane", function() return T.focused() == view end)
T.pass("the file picker opens in a floating Rex pane and returns to the editor")

T.key(view, "space", "/")
layer = T.new_block("nvim.view", { view }, 100, 30)
T.type(layer, "found")
T.wait("search results", function() return T.screen(layer):find("1/1", 1, true) and T.screen(layer):find("needle.lua", 1, true) end)
T.key(layer, "escape", "escape")
T.wait("the floating pane to close", function() return #T.blocks("nvim.view") == 1 end)
T.key(view, "space", "w", "v")
local split = T.new_block("nvim.view", { view })
T.key(split, "space", "w", "d")
T.wait("the split to close", function() return #T.blocks("nvim.view") == 1 end)
T.pass("project search finds text, escape closes it, and the pane keys work")

T.focus(view)
T.wait("focus", function() return T.state(view).active end)
T.key(view, "i")
T.type(view, "-- saved")
T.key(view, "super+s")
T.wait("cmd+s to save", function() return not T.state(view).modified and vim.fn.readfile(T.root .. "/lib/needle.lua")[1]:find("saved", 1, true) end)
T.pass("cmd+s saves, also while typing")

T.key(view, "escape")
T.key(view, "space", "/")
layer = T.new_block("nvim.view", { view }, 100, 30)
T.wait("the search box", function() return T.lua("return vim.api.nvim_get_mode().mode") == "i" end)
T.lua([[vim.diagnostic.set(vim.api.nvim_create_namespace("test"), vim.fn.bufnr("needle.lua"),
  { { lnum = 0, col = 0, message = "late problem" } })]])
T.key(layer, "escape", "escape")
T.wait("the problem", function() return T.screen(view):find("late problem", 1, true) end)
T.pass("problems found while a search is open show up afterwards")

T.write(T.root .. "/tool.lua", { "local M = {}", "local function helper()", "  local value = 1", "end", "function M.run() end" })
T.ex(view, "edit tool.lua")
T.wait("the file", function() return T.state(view).path == T.root .. "/tool.lua" end)
T.key(view, "space", "c", "s")
local outline = T.new_block("nvim.outline", {}, 40, 10)
T.wait("the functions", function()
  local rows = T.state(outline).rows
  return #rows == 2 and rows[1].name == "helper" and rows[2].name == "run"
end)
T.key(outline, "q")
T.wait("the outline to close", function() return #T.blocks("nvim.outline") == 0 end)
T.ex(view, "edit lib/needle.lua")
T.wait("the file", function() return T.state(view).path == T.root .. "/lib/needle.lua" end)
T.pass("space c s shows the functions of a file, also without a language server")

local function popups()
  return T.lua([[local widest = 0
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local config = vim.api.nvim_win_get_config(win)
      if config.relative ~= "" then widest = math.max(widest, config.width) end
    end
    return { widest, vim.o.columns }]])
end
local function search()
  T.focus(view)
  T.key(view, "space", "space")
  layer = T.new_block("nvim.view", { view }, 86, 30)
end
local function closed() return #T.blocks("nvim.view") == 1 end

search()
T.focus(view)
T.focus(layer)
T.wait("the picker despite the focus change", function() return T.screen(layer):find("needle.lua", 1, true) end)
T.lua("vim.o.eventignore = 'VimResized'")
T.resize(layer, 94, 30)
vim.wait(40)
T.lua("vim.o.eventignore = ''")
T.wait("the picker to fill the pane", function() return vim.deep_equal(popups(), { 94, 94 }) end)
T.lua("vim.o.columns = 70")
T.wait("the size to recover", function() return vim.deep_equal(popups(), { 94, 94 }) end)
T.cli("block", "close", "-s", T.sid, layer)
T.wait("the pane to close", closed)
vim.wait(600)
messages = T.lua("return vim.fn.execute('messages')")
assert(not messages:find("stack traceback", 1, true), messages)
T.pass("a picker follows its pane through focus changes, resizes and closing")

local keymap = T.cli("keymap")
assert(keymap:find("cmd+p", 1, true) and keymap:find("cmd+/", 1, true), keymap)
T.cli("do", "-s", T.sid, "-b", view, "editor_key", "key=cmd+p")
layer = T.new_block("nvim.view", { view }, 86, 30)
T.wait("cmd+p", function() return T.screen(layer):find("needle.lua", 1, true) end)
T.key(layer, "escape", "escape")
T.wait("the picker to close", closed)
T.cli("do", "-s", T.sid, "-b", view, "editor_key", "key=cmd+/")
T.wait("cmd+/ to uncomment the line", function() return vim.startswith(T.lua("return vim.api.nvim_get_current_line()"), "saved") end)
-- No app is connected here, so all that can be seen is who was asked.
local ok, err = T.try("do", "-s", T.sid, "-b", T.anchor, "editor_key", "key=cmd+p")
assert(not ok and err:find("client action was not delivered", 1, true), err)
T.pass("cmd+p and cmd+/ go to a focused editor, and to Rex outside rex.nvim")
