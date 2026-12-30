-- Popups of any plugin that cover most of a pane move to a floating pane.
local T = ...
T.write(T.root .. "/first.lua", { "return 'one'" })
T.write(T.root .. "/other.lua", { "return 'other'" })
T.write(T.dir .. "/config/mine/init.lua", {
  "vim.g.mapleader = ' '",
  "local function size() return math.floor(vim.o.columns * 0.8), math.floor(vim.o.lines * 0.8) end",
  "local function open(width, height, title)",
  "  local buf, lines = vim.api.nvim_create_buf(false, true), {}",
  "  for i = 1, 60 do lines[i] = 'line ' .. i end",
  "  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)",
  "  local function place()",
  "    return { relative = 'editor', width = width, height = height, border = 'single', title = title,",
  "      row = math.floor((vim.o.lines - height) / 2) - 1, col = math.floor((vim.o.columns - width) / 2) - 1 }",
  "  end",
  "  local win = vim.api.nvim_open_win(buf, true, place())",
  "  vim.keymap.set('n', 'q', '<cmd>close<cr>', { buffer = buf })",
  "  vim.keymap.set('n', 'o', function() open(20, 1, 'Small') end, { buffer = buf })",
  "  vim.keymap.set('n', '<cr>', '<cmd>close<cr><cmd>edit other.lua<cr>', { buffer = buf })",
  "  return win, place",
  "end",
  "local function resized(run) vim.api.nvim_create_autocmd('VimResized', { callback = run }) end",
  "vim.keymap.set('n', '<leader>a', function()", -- lays itself out again, as most plugins do
  "  local width, height = size()",
  "  local win = open(width, height, ' Follows ')",
  "  resized(function()",
  "    if not vim.api.nvim_win_is_valid(win) then return true end",
  "    local width, height = size()",
  "    vim.api.nvim_win_set_config(win, { relative = 'editor', row = 2, col = 3, width = width, height = height })",
  "  end)",
  "end)",
  "vim.keymap.set('n', '<leader>b', function() local w, h = size() open(w, h, 'Ignores') end)",
  "vim.keymap.set('n', '<leader>c', function()",
  "  local win, place = open(60, 20, 'Fixed')",
  "  resized(function()",
  "    if not vim.api.nvim_win_is_valid(win) then return true end",
  "    vim.api.nvim_win_set_config(win, place())",
  "  end)",
  "end)",
  "vim.keymap.set('n', '<leader>d', function() open(30, 5, 'Small') end)",
  "vim.keymap.set('n', '<leader>e', function() vim.defer_fn(function() open(60, 25, 'Late') end, 1000) end)",
})
T.write(T.dir .. "/init.lua", { ('require("rex_nvim") { nvim = %q, config = "mine" }'):format(vim.v.progpath) })
T.cli("config", "reload")
local tab = vim.json.decode(T.wait("the project to open", function() -- refused while the plugin restarts
  local ok, out = T.try("do", "-s", T.sid, "-b", T.anchor, "open_project", "root=" .. T.root, "--json")
  return ok and out
end))
local view = (tab.result or tab).view
T.resize(view, 80, 30)
T.wait("Neovim", function() return T.state(view).window end, 20000)
T.ex(view, "edit first.lua")
T.shows(view, "return 'one'")

-- The app decides how many cells a floating pane has. This one has a tab of 160
-- columns and 45 rows, two of which are the title and border of the pane.
local known, columns, rows = { view }, 160, 45
-- Over a slow connection its answer takes a while.
local shown, lag, coming = {}, 0, {}
local function fit(id)
  for _, window in ipairs(T.view().windows) do
    for _, layer in ipairs(window.layers) do
      if layer.kind == "floating" and layer.layout.block_id == id then
        local width, height = math.floor(layer.bounds[3] * columns), math.floor(layer.bounds[4] * rows) - 2
        local size = { id = id, width = width, height = height }
        if not vim.deep_equal(coming.size, size) then coming = { size = size, at = vim.uv.now() + lag } end
        if not vim.deep_equal(shown, size) and vim.uv.now() >= coming.at then
          T.resize(id, width, height)
          shown = size
        end
        return true
      end
    end
  end
end
--- Wait until the popup fills its pane, except for a column and row or two.
local function fills(id, what)
  T.wait(what or "the popup to fill its pane", function()
    if not fit(id) then return end
    local lines = vim.split(vim.trim(T.screen(id)), "\n")
    local width = vim.fn.strdisplaywidth(lines[1])
    return lines[1]:find("^┌.*┐$") and lines[#lines]:find("^└.*┘$")
      and shown.width - width <= 2 and shown.height - #lines <= 2
  end)
end
local function floating()
  local id = T.new_block("nvim.view", known, 80, 24)
  assert(fit(id), "It is not a floating pane")
  return id
end
local function closed(id)
  T.wait("the floating pane to close", function() return #T.blocks("nvim.view") == #known end)
  T.wait("focus on the pane below", function() return T.focused() == id and T.state(id).active end)
end

T.key(view, "space", "a")
local popup = floating()
fills(popup)
T.equal({ shown.width > 120, shown.height > 30 }, { true, true }, "Larger than the pane it came from")
T.equal(T.title(popup), "Follows", "The title")
assert(not T.screen(view):find("┌", 1, true), "The popup is in one place only")
T.pass("a large popup moves to a floating pane and gets its share of the tab")

T.key(popup, "o")
T.shows(popup, "Small")
local before = vim.deepcopy(shown)
vim.wait(500, function() return not fit(popup) end, 50)
T.equal(shown, before, "The size of the pane with a small popup on top")
T.ex(popup, "close")
fills(popup)
T.key(popup, "q")
closed(view)
T.pass("a small popup on top of it stays there, and closing it closes the pane")

T.key(view, "space", "b")
popup = floating()
fills(popup)
T.equal(shown.width > 120, true, "Larger than the pane it came from")
columns, rows = 100, 30
fills(popup, "the popup to shrink with the tab")
columns, rows = 160, 45
fills(popup, "the popup to grow with the tab")
T.key(popup, "q")
closed(view)
T.pass("a popup that ignores the size of the screen is resized")

T.key(view, "space", "c")
popup = floating()
fills(popup)
T.equal(shown.width <= 65, true, "As narrow as the popup")
T.key(popup, "q")
closed(view)
T.pass("a popup with a fixed size gets a pane that fits it")

T.key(view, "space", "c")
popup = floating()
lag = 700
fills(popup)
vim.wait(1500, function() return not fit(popup) end, 50)
fills(popup, "the pane to keep that size")
lag = 0
T.key(popup, "q")
closed(view)
T.pass("also when the app takes a while to change its size")

T.key(view, "space", "d")
T.shows(view, "Small")
vim.wait(400)
T.equal(#T.blocks("nvim.view"), 1, "The number of panes")
T.key(view, "q")
T.wait("it to close", function() return not T.screen(view):find("Small", 1, true) end)
T.pass("a small popup stays in its pane")

T.key(view, "space", "a", "3", "j") -- before the floating pane is there
popup = floating()
T.wait("the keys to reach the popup", function() return T.lua("return vim.fn.line('.')") == 4 end)
T.cli("block", "close", "-s", T.sid, popup)
closed(view)
T.equal(T.lua("return #vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= '' end, vim.api.nvim_list_wins())"),
  0, "Popups that are left")
T.pass("keys typed at once reach the popup, and closing the pane closes it")

T.ex(view, "vsplit")
local split = T.new_block("nvim.view", known, 80, 30)
known[2] = split
T.focus(view)
T.wait("focus", function() return T.state(view).active end)
T.key(view, "space", "a")
popup = floating()
fills(popup)
T.key(popup, "enter")
T.wait("the file in the pane below", function() return T.state(view).path == T.root .. "/other.lua" end)
closed(view)
T.equal(T.state(split).path, T.root .. "/first.lua", "The file in the other pane")
T.key(view, "space", "a")
popup = floating()
fills(popup)
vim.wait(1000) -- until then, Rex can still report the pane below as focused
T.focus(split)
closed(split)
T.pass("with two panes, it returns to the one it came from, and a click on the other one closes it")

known[2] = nil
T.ex(split, "quit")
closed(view)
T.key(view, "space", "e")
local shell = T.agent()
T.focus(shell)
T.shows(view, "Late")
vim.wait(300)
T.equal({ #T.blocks("nvim.view"), (T.focused()) }, { 1, shell }, "The number of panes, and the one with the focus")
T.focus(view)
popup = floating()
fills(popup)
T.key(popup, "q")
closed(view)
T.pass("a popup that opens while another tab is active waits for its pane to have the focus")
