-- A person's own configuration instead of the bundled one. Downloads plugins.
local T = ...
local function open()
  -- Refused while the plugin restarts.
  local tab = vim.json.decode(T.wait("the project to open", function()
    local ok, out = T.try("do", "-s", T.sid, "-b", T.anchor, "open_project", "root=" .. T.root, "--json")
    return ok and out
  end))
  tab = tab.result or tab
  T.resize(tab.view, 120, 30)
  T.equal(tab.tree, nil, "No tree that the configuration did not ask for")
  return tab.view
end
local function start(name, lines)
  if lines then T.write(T.dir .. "/config/" .. name .. "/init.lua", lines) end
  T.write(T.dir .. "/init.lua", { ('require("rex_nvim") { nvim = %q, config = %q }'):format(vim.v.progpath, name) })
  T.cli("config", "reload")
  return open()
end
local function go_on(view)
  T.key(view, "enter")
  T.wait("the editor", function() return T.screen(view):find("NORMAL", 1, true) end)
end
local function quit(view)
  local pid = T.pid(view)
  T.ex(view, "qa")
  T.ends(pid)
  T.wait("the panes to close", function() return #T.blocks("nvim.view") == 0 end)
end

T.write(T.root .. "/first.lua", { "return 'one'" })
T.write(T.root .. "/tool.lua", { "local function helper()", "end", "return helper" })
T.write(T.root .. "/lib/needle.lua", { "return 'found it'" })
T.write(T.root .. "/lib/other.lua", { "return 'something else'" })

local view = start("typo")
T.shows(view, "There is no configuration in")
go_on(view)
quit(view)
T.pass("a mistyped name of a configuration shows in the pane")

view = start("broken", { "vim.o.number = true", "no_such_function()" })
T.wait("the reason", function() return T.screen(view):find("no_such_function", 1, true) end, 10000)
T.key(view, "enter")
T.ex(view, "edit first.lua")
T.wait("the file with a line number", function() return T.screen(view):find("1 return 'one'", 1, true) end)
quit(view)
T.pass("errors in the configuration show in the pane, and the editor still works")

view = start("mine", {
  "vim.g.mapleader = ' '",
  "vim.g.answer = vim.fn.input('Your name: ')",
  "vim.o.laststatus, vim.o.showtabline = 3, 2",
  "local gh = 'https://github.com/'",
  "vim.pack.add({ gh .. 'nvim-lua/plenary.nvim', gh .. 'nvim-telescope/telescope.nvim', gh .. 'nvim-tree/nvim-web-devicons',",
  "  gh .. 'stevearc/aerial.nvim', { src = gh .. 'MunifTanjim/nui.nvim', version = '0.4.0' },",
  "  { src = gh .. 'nvim-neo-tree/neo-tree.nvim', version = '3.42.0' } })",
  "require('nvim-web-devicons').setup()",
  "require('neo-tree').setup({})",
  "require('aerial').setup({})",
  "vim.keymap.set('n', '<leader>f', '<cmd>Telescope find_files<cr>')",
  "vim.keymap.set('n', '<leader>e', '<cmd>Neotree toggle<cr>')",
  "vim.keymap.set('n', '<C-h>', '<C-w><C-h>')",
  "vim.keymap.set('n', '<C-l>', '<cmd>wincmd l<cr>')",
})
T.wait("Neovim", function() return T.state(view).window end, 80000)
T.equal(T.lua("return vim.env.MYVIMRC"), T.dir .. "/config/mine/init.lua", "The configuration")
T.shows(view, "got no answer")
go_on(view)
T.pass("it starts and downloads its plugins, even if it asks something")

T.ex(view, "edit first.lua")
T.wait("an icon in the title", function() return T.title(view):find("^[^%w]+ first.lua$") end)
T.ex(view, "vsplit lib/other.lua")
local split = T.new_block("nvim.view", { view }, 60, 30)
T.shows(split, "something else")
T.focus(split)
T.wait("focus", function() return T.state(split).active end)
T.key(split, "ctrl+l") -- without 'splitright', the new one is on the left
T.wait("focus on the right", function() return T.focused() == view end)
T.key(view, "ctrl+h")
T.wait("focus on the left", function() return T.focused() == split end)
T.pass("splits are panes, and its own keys move between them")

T.focus(view)
T.wait("focus", function() return T.state(view).active end)
T.key(view, "space", "f")
local layer = T.new_block("nvim.view", { view, split }, 100, 30)
T.shows(layer, "needle.lua")
T.equal(T.title(layer), "\u{f002} Find Files", "The title of the picker")
T.key(layer, "escape", "escape")
T.wait("the floating pane to close", function() return #T.blocks("nvim.view") == 2 end)
T.wait("focus back on the right", function() return T.focused() == view and T.state(view).active end)
T.key(view, "space", "f")
layer = T.new_block("nvim.view", { view, split }, 100, 30)
T.shows(layer, "first.lua")
T.type(layer, "needle")
T.wait("one result", function() return T.screen(layer):find("1 / 4", 1, true) end)
T.key(layer, "enter")
T.wait("the file on the right", function() return T.state(view).path == T.root .. "/lib/needle.lua" end)
T.equal(T.state(split).path, T.root .. "/lib/other.lua", "The file on the left")
T.pass("Telescope gets a floating pane and opens the file where it was called")

T.wait("the floating pane to close", function() return #T.blocks("nvim.view") == 2 end)
T.key(view, "space", "e")
local tree = T.new_block("nvim.tree", {}, 40, 20)
T.shows(tree, "needle.lua") -- it goes to the file in the editor first
T.ex(tree, "call search('first.lua')")
T.key(tree, "enter")
T.wait("the file in a file pane", function() return T.state(view).path == T.root .. "/first.lua" end)
T.equal(T.state(tree).filetype, "neo-tree", "The tree is still there")
T.focus(tree)
T.wait("focus on the tree", function() return T.focused() == tree and T.state(tree).active end)
T.key(tree, "space", "f")
layer = T.new_block("nvim.view", { view, split }, 100, 30)
T.shows(layer, "first.lua")
T.type(layer, "needle")
T.wait("one result", function() return T.screen(layer):find("1 / 4", 1, true) end)
T.key(layer, "enter")
T.wait("the file in a file pane", function() return T.state(view).path == T.root .. "/lib/needle.lua" end)
T.pass(":Neotree is the tree pane, also as a place to start Telescope from")

T.ex(view, "colorscheme rex")
T.equal(T.lua("return vim.g.colors_name"), "rex", "The color scheme")
T.pass(":colorscheme rex works")

T.ex(view, "edit tool.lua")
T.shows(view, "helper()")
T.ex(view, "AerialToggle")
local outline = T.new_block("nvim.outline", {}, 40, 10)
T.shows(outline, "helper")
T.key(outline, "q")
T.wait("the outline to close", function() return #T.blocks("nvim.outline") == 0 end)
T.pass(":AerialToggle is the outline pane")

T.focus(view)
T.edit(view, T.root .. "/first.lua", "-- unsaved ")
local pid = T.pid(view)
T.cli("block", "close", "-s", T.sid, split)
T.cli("block", "close", "-s", T.sid, tree)
T.cli("block", "close", "-s", T.sid, view)
T.ends(pid)
T.equal(vim.fn.readfile(T.root .. "/first.lua"), { "return 'one'" }, "The file on disk")
view = open()
T.shows(view, "got no answer")
go_on(view)
T.shows(view, "-- unsaved return 'one'")
T.pass("unsaved text is there again, as with the bundled configuration")

assert(not T.cli("keymap"):find("editor_key", 1, true), "Rex keeps its keys")
T.pass("cmd+p and cmd+/ stay with Rex")

T.ex(view, "qa!")
T.wait("the pane to close", function() return #T.blocks("nvim.view") == 0 end)
view = T.open(false).view
T.wait("the editor", function() return T.screen(view):find("NORMAL", 1, true) end)
T.equal(T.lua("return vim.fn.exists(':Telescope')"), 0, "Plugins")
T.pass("clean=true leaves the configuration out")
