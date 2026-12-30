local T = ...
local file, other = T.root .. "/src/hello.txt", T.root .. "/zebra.txt"
local lines = { "hello", "second line" }
for i = 3, 40 do lines[i] = "line " .. i end
T.write(file, lines)
T.write(other, { "other buffer" })

local tab = T.open()
local a = tab.view
T.ex(a, "set splitright splitbelow")
T.ex(a, "edit src/hello.txt")
T.wait("the file", function() return T.state(a).path == file end)
T.wait("the status line", function() return T.screen(a):find("src/hello.txt", 1, true) end)

local known = { a }
T.ex(a, "vsplit")
local b = T.new_block("nvim.view", known, 50)
local first, second = T.state(a), T.state(b)
assert(first.pid == second.pid and first.buffer == second.buffer and first.window ~= second.window)
T.wait("focus on the split", function() return T.focused() == b and T.state(b).active end)
T.pass(":vsplit opens a Rex pane")

T.key(b, "shift+g")
T.wait("the last line", function() return T.state(b).cursor[1] == #lines end)
T.equal(T.state(a).cursor[1], 1, "Each pane has its own cursor")
T.key(b, "g", "g")
T.type(b, "Ishared ")
T.key(b, "escape")
T.wait("the shared edit", function() return T.screen(a):match("^shared hello") end)
T.focus(a)
T.wait("focus", function() return T.state(a).active end)
T.key(a, "u")
T.wait("undo from the other pane", function() return T.screen(b):match("^hello") end)
T.pass("panes share buffers and undo, not cursors")

vim.list_extend(known, { b })
T.ex(a, "split zebra.txt")
local c = T.new_block("nvim.view", known, 50)
T.wait("the other file", function() return T.state(c).path == other end)
known[#known + 1] = c
T.ex(c, "help")
local help = T.new_block("nvim.view", known, 78)
T.wait("help", function() return T.state(help).buftype == "help" end)
T.ex(help, "q")
T.wait("the help pane to close", function() return #T.blocks("nvim.view") == 3 end)
T.pass(":split, :help and :q open and close panes")

local _, before = T.focused()
T.focus(a)
T.wait("focus", function() return T.state(a).active end)
T.ex(a, "tabedit zebra.txt")
local d = T.new_block("nvim.view", known, 50)
T.wait("a new Rex tab", function()
  local _, window = T.focused()
  return window.window_id ~= before.window_id
end)
for _, id in ipairs(known) do assert(T.state(id).window, "Panes must survive :tabedit") end
T.wait("the file in the tab", function() return T.state(d).path == other end)
T.pass(":tabedit opens a Rex tab and keeps the other panes")

T.focus(a)
T.wait("focus", function() return T.state(a).active end)
T.ex(a, [[lua require("rex_nvim").navigate("right")]])
T.wait("focus on a split", function() return T.focused() == b end)
T.focus(a)
T.ex(a, ("lua vim.api.nvim_set_current_win(%d)"):format(T.state(b).window))
T.wait("Rex to follow Neovim", function() return T.focused() == b end)
T.pass("focus moves both ways between Rex and Neovim")

T.focus(a)
T.wait("focus", function() return T.state(a).active end)
T.type(a, ":echo 'abc'")
T.wait("the command line", function() return T.screen(a):find(":echo 'abc'", 1, true) end)
T.key(a, "escape")
T.wait("the status line again", function() return T.screen(a):find("NORMAL", 1, true) end)
T.pass("the command line appears in the focused pane")

T.ex(a, "echo 'one' | echo 'two' | echo 'three'")
T.wait("a prompt", function() return T.screen(a):find("Press ENTER", 1, true) end)
T.resize(a, 58, 12)
T.focus(b)
T.focus(a)
T.key(a, "enter")
T.wait("the prompt to end", function() return T.state(a).width == 58 and not T.screen(a):find("Press ENTER", 1, true) end)
T.lua("vim.schedule(function() vim.api.nvim_echo({ { 'from a plugin' } }, false, {}) end)")
T.wait("a message", function() return T.screen(a):find("from a plugin", 1, true) end)
T.wait("the status line without a key press", function() return T.screen(a):find("NORMAL", 1, true) end)
T.pass("a prompt does not block the keys that end it, and messages fade")

local before = T.screen(a)
T.lua([[local buf = vim.api.nvim_create_buf(false, true)
  _G.veil = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 0, col = 0, width = 200, height = 50, style = "minimal", border = "none" })
  vim.wo[_G.veil].winblend = 60
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "", "", "", "veil" })]])
T.wait("a transparent window", function() return T.screen(a):find("veil", 1, true) end)
T.equal(T.screen(a):match("^[^\n]+"), before:match("^[^\n]+"), "Text shows through a transparent window")
T.lua("vim.api.nvim_win_close(_G.veil, true)")
T.wait("it to close", function() return not T.screen(a):find("veil", 1, true) end)
T.lua([[local buf = vim.api.nvim_create_buf(false, true)
  _G.note = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 0, col = 0, width = 20, height = 1, style = "minimal", border = "none" })
  vim.wo[_G.note].winblend = 5
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a b" })]])
T.wait("a readable popup", function() return vim.trim(T.screen(a):match("^[^\n]*"):sub(1, 20)) == "a b" end)
T.lua("vim.api.nvim_win_close(_G.note, true)")
T.wait("it to close", function() return not T.screen(a):find("^a b") end)
T.pass("the text below shows through a backdrop, but not through a popup")

local function mouse(id, action, x, y)
  T.cli("api", "call", "-s", T.sid, "block.event", vim.json.encode({
    block_id = id, event = { type = "mouse", payload = { action = action, button = "left", x = x, y = y } } }))
end
mouse(a, "press", 1, 1)
T.wait("a click", function() return T.state(a).cursor[1] == 2 end)
mouse(a, "motion", 5, 1)
T.wait("a selection", function() return T.state(a).mode == "v" end)
mouse(a, "release", 5, 1)
T.key(a, "escape")
T.pass("mouse")

local events = {}
local stream = vim.system({ vim.fn.exepath(vim.env.REX or "rex"), "-S", "unix://" .. T.dir .. "/server.sock",
  "events", "-s", T.sid, "--json" }, { stdout = function(_, data) events[#events + 1] = data end })
vim.wait(400)
T.focus(a)
T.wait("focus", function() return T.state(a).active end)
T.type(a, 'gg"+yy')
T.wait("a clipboard event", function() return table.concat(events):find("clipboard_written", 1, true) end)
stream:kill(15)
T.pass("yanks reach the clipboard of the computer showing the pane")

local panes = T.blocks("nvim.view")
T.lua([[local function open()
    vim.cmd("noautocmd botright split")
    vim.api.nvim_win_set_buf(0, vim.api.nvim_create_buf(false, true))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a list" })
    vim.bo.filetype = "results"
  end
  vim.schedule(function() vim.api.nvim_win_call(0, open) end)
  return true]])
local list = T.new_block("nvim.view", panes)
T.shows(list, "a list")
T.wait("its name", function() return T.title(list) == "results" end)
assert(T.focused() == a and T.state(a).active, "The focus stays")
T.ex(list, "q")
T.wait("it to close", function() return #T.blocks("nvim.view") == #panes end)
T.pass("a split that a plugin opens on the quiet is a pane too, and leaves the focus alone")

local function popup()
  T.lua([[require("rex_nvim").layer(function()
      vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, { relative = "editor", row = 1, col = 1, width = 20, height = 5 })
      vim.keymap.set("n", "<esc>", "<cmd>close<cr>", { buffer = true })
    end) return true]])
  local layer = T.new_block("nvim.view", panes)
  T.wait("focus on the popup", function() return T.focused() == layer end)
  vim.wait(300)
  return layer
end
for _, id in ipairs(panes) do
  T.focus(id)
  T.wait("focus", function() return T.state(id).active end)
  T.key(popup(), "escape")
  T.wait("focus back on the same pane", function() return T.focused() == id and T.state(id).active end)
  T.cli("block", "close", "-s", T.sid, popup())
  T.wait("focus back after closing it in Rex", function() return T.focused() == id and T.state(id).active end)
end
T.pass("closing a popup returns to the pane that opened it, also when there are several")

T.cli("block", "close", "-s", T.sid, popup())
T.wait("focus back", function() return T.focused() == panes[#panes] end)
local next_popup = popup()
vim.wait(300)
T.equal(T.focused(), next_popup, "The popup opened right after another one was closed in Rex")
T.key(next_popup, "escape")
T.wait("it to close", function() return #T.blocks("nvim.view") == #panes end)
T.pass("a popup stays open when the one before it was only just closed in Rex")
T.focus(a)
T.wait("focus", function() return T.state(a).active end)

T.ex(a, "RexTerminal echo from-terminal")
local terminal = T.wait("a terminal", function()
  for _, id in ipairs(T.blocks("terminal.shell")) do if id ~= T.anchor then return id end end
end)
T.wait("its output", function() return T.screen(terminal):find("from-terminal", 1, true) end)
T.pass(":RexTerminal runs in a Rex terminal")

vim.fn.mkdir(T.root .. "/.git", "p")
T.write(T.root .. "/deep/er/file.txt", { "x" })
local shell = T.json("new", "elsewhere", "-c", T.root .. "/deep/er", "--json")
local sid, pane = shell.session_id, shell.initial_windows[1].block_ids[1]
T.wait("the shell", function()
  local ok, out = T.try("block", "call", "-s", sid, "-b", pane, "process")
  return ok and out:find("/deep/er", 1, true)
end)
local opened = vim.json.decode(T.cli("do", "-s", sid, "-b", pane, "open_project", "clean=true", "--json"))
opened = opened.result or opened
T.sid = sid
T.equal(opened.root, T.root, "The project of the focused pane")
T.pass("open_project finds the project of the focused pane")
