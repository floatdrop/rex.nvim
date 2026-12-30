-- Exercises Neo-tree in a real tiled Rex pane with the bundled plugins.
local T = ...
T.write(T.root .. "/main.lua", { "local value = 42" })
T.write(T.root .. "/src/deep/needle.lua", { "return 'searchprobe'" })
T.write(T.root .. "/notes.txt", { "notes" })
local tab = T.open(true)
local tree, view = tab.tree, tab.view

local function file(pane, name)
  T.wait(name .. " in the editor", function()
    return T.state(pane).path == T.root .. "/" .. name and T.focused() == pane
  end)
  T.equal(T.state(tree).filetype, "neo-tree", "Files do not replace the tree")
end

local function row(name)
  for i, line in ipairs(vim.split(T.screen(tree), "\n")) do
    if line:find(name, 1, true) then return i end
  end
end
local function selected(name)
  T.wait(name .. " selected in the tree", function() return T.state(tree).cursor[1] == row(name) end)
end

--- Go to the last file. Neo-tree refreshes when it gets the focus, and puts the
--- cursor back after that, so wait until it stays there.
local function last(name)
  T.wait(name .. " to stay selected", function()
    T.key(tree, "shift+g")
    return not vim.wait(800, function() return T.state(tree).cursor[1] ~= row(name) end, 80)
  end, 15000)
end

T.shows(tree, "main.lua")
T.equal(T.title(tree), "\u{f024b} " .. vim.fs.basename(T.root), "The title of the tree")
T.equal(T.state(tree).filetype, "neo-tree", "The tree is a Neo-tree buffer")
T.equal(T.pid(tree), T.pid(view), "The same project Neovim")
T.equal(T.focused(), view, "Initial focus")
T.key(view, "ctrl+h")
T.wait("focus on the tree", function() return T.focused() == tree end)
last("notes.txt")
T.key(tree, "enter")
file(view, "notes.txt")
T.pass("Neo-tree is a tiled Neovim window and Enter opens a file in the editor")

-- Use a single script so that two clicks arrive within 'mousetime'.
local function click(name, times)
  T.cli("do", "-s", T.sid, "-e", ([[
    for _ = 1, %d do
      for _, action in ipairs({ "press", "release" }) do
        assert(rex.call("block.event", { session_id = %q, block_id = %q,
          event = { type = "mouse", payload = { action = action, button = "left", x = 6, y = %d } } }))
      end
    end
  ]]):format(times, T.sid, tree, row(name) - 1))
end
vim.wait(1000) -- Neo-tree is still busy going to the file that was just opened
T.focus(tree)
click("main.lua", 1)
selected("main.lua")
T.equal(T.state(view).path, T.root .. "/notes.txt", "One click only selects")
T.key(tree, "s")
local split = T.new_block("nvim.view", { view })
file(split, "main.lua")
T.focus(tree)
click("notes.txt", 2)
file(split, "notes.txt")
T.equal(#T.blocks("nvim.view"), 2, "Double-click reuses the active split")
T.ex(split, "q")
T.wait("the split to close", function() return #T.blocks("nvim.view") == 1 end)
T.focus(view)
T.ex(view, "edit src/deep/needle.lua")
file(view, "src/deep/needle.lua")
selected("needle.lua")
T.pass("click selects, s splits, double-click reuses the split, and the tree reveals nested files")

-- Resolve a search from each sidebar. A picker opened in the wrong window
-- would overwrite the tree on selection or insert the chord into the file.
local function search(from, grep)
  T.focus(view)
  T.ex(view, "edit main.lua")
  file(view, "main.lua")
  if not grep then
    T.key(view, "i")
    T.wait("Insert mode", function() return T.state(view).mode == "i" end)
  end
  T.focus(from)
  if grep then T.key(from, "shift+cmd+f") else T.key(from, "space", "space") end
  local layer = T.new_block("nvim.view", { view }, 100, 30)
  T.type(layer, grep and "searchprobe" or "needle")
  T.shows(layer, "needle.lua")
  T.shows(layer, "searchprobe")
  T.key(layer, "enter")
  file(view, "src/deep/needle.lua")
  T.wait("the picker to close", function() return #T.blocks("nvim.view") == 1 end)
  T.equal(T.lua('return vim.fn.getbufvar("main.lua", "&modified")'), 0, "No shortcut text in the file")
end
search(tree, false)
search(tree, true)
T.focus(tree)
T.key(tree, "space", "c", "s")
local outline = T.new_block("nvim.outline", {}, 40, 12)
local _, window = T.focused()
local layout = window.layers[1].layout.split
T.equal(layout.before.split.before.block_id, tree, "The tree stays above the outline")
T.equal(layout.before.split.after.block_id, outline, "Outline below the tree")
search(outline, false)
search(outline, true)
T.focus(outline)
T.key(outline, "space", "q")
T.equal(T.focused(), outline, "Unknown shortcuts do not trigger outline actions")
T.key(outline, "q")
T.wait("the outline to close", function() return #T.blocks("nvim.outline") == 0 end)
T.wait("focus on the editor", function() return T.focused() == view end)
T.pass("Space Space and Cmd-Shift-F from the tree and outline open results in the editor")

-- The prompt is a Neovim float inside the tree, not another Rex pane.
T.focus(tree)
last("notes.txt")
T.key(tree, "a")
T.wait("create prompt", function() return T.state(tree).mode == "i" end)
T.type(tree, "created.txt")
T.key(tree, "enter")
T.wait("new file", function() return vim.uv.fs_stat(T.root .. "/created.txt") and T.state(tree).mode == "n" end)
selected("created.txt")
T.key(tree, "r")
T.wait("rename prompt", function() return T.state(tree).mode == "i" end)
T.key(tree, "ctrl+u")
T.type(tree, "moved.txt")
T.key(tree, "enter")
T.wait("renamed file", function()
  return vim.uv.fs_stat(T.root .. "/moved.txt") and not vim.uv.fs_stat(T.root .. "/created.txt")
end)
T.shows(tree, "moved.txt")
T.equal(#T.blocks("nvim.view"), 1, "The file prompts stayed in the tree")
T.pass("Neo-tree add and rename prompts work inside the sidebar")

local win = T.state(tree).window
T.cli("api", "call", "server.plugin_restart", '{"name":"rex.nvim"}')
T.wait("the tree to reconnect", function() return T.state(tree).window == win and row("moved.txt") end, 10000)
T.focus(tree)
T.cli("do", "-s", T.sid, "-b", tree, "editor_key", "key=cmd+p")
local layer = T.new_block("nvim.view", { view }, 100, 30)
T.shows(layer, "main.lua")
T.key(layer, "escape", "escape")
T.wait("the picker to close", function() return #T.blocks("nvim.view") == 1 end)
T.pass("Cmd-P reaches the picker after a plugin restart")

T.focus(tree)
T.key(tree, "q")
T.wait("q to close the tree only", function() return #T.blocks("nvim.tree") == 0 and T.focused() == view end)
local function reopen()
  T.key(view, "space", "e")
  tree = T.new_block("nvim.tree", { tree }, 40, 16)
  T.shows(tree, "notes.txt")
  T.wait("focus on the new tree", function() return T.focused() == tree end)
end
reopen()
local release = T.close_undoable(tree)
reopen()
release()
T.equal(#T.blocks("nvim.tree"), 1, "Just one tree")
T.focus(view)
T.ex(view, "q")
T.wait("the tree on its own", function() return #T.blocks("nvim.view") == 0 and T.focused() == tree end)
last("notes.txt")
T.key(tree, "enter")
view = T.new_block("nvim.view", { view })
file(view, "notes.txt")
T.pass("the tree can be closed and reopened, and a tree alone opens a new editor")
