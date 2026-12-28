local T = ...
local function git(...)
  local result = vim.system({ "git", "-C", T.root, "-c", "user.name=t", "-c", "user.email=t@example.com", ... }, { text = true }):wait()
  assert(result.code == 0, result.stderr)
end
T.write(T.root .. "/src/one.txt", { "one" })
T.write(T.root .. "/src/deep/two.txt", { "two" })
T.write(T.root .. "/notes.txt", { "notes" })
T.write(T.root .. "/.gitignore", { "*.log" })
git("init", "-q")
git("add", ".")
git("commit", "-qm", "first")

local function read(path) return uv.fs_stat(T.root .. "/" .. path) and vim.fn.readfile(T.root .. "/" .. path)[1] end
uv = vim.uv
local tab = T.open()
local tree, view = tab.tree, tab.view
T.equal(T.title(tree), "\u{f024b} " .. vim.fs.basename(T.root), "The title of the tree")
local function find(path)
  for i, row in ipairs(T.state(tree).rows) do
    if row.path == T.root .. "/" .. path then return i - 1, row end
  end
end
local function row(path) return T.wait(path .. " in the tree", function() return (find(path)) end) end
local function status(path) return select(2, find(path)).status end
local function message(text) return (T.state(tree).message or ""):find(text, 1, true) end
local function select_row(path)
  local target = row(path)
  T.wait("the selection", function()
    local selected = T.state(tree).selected
    local current = selected and find(selected:sub(#T.root + 2))
    if current == target then return true end
    T.key(tree, current and current > target and "k" or "j")
  end)
end
T.ex(view, "let g:rex_trash = 'rm'")

select_row("notes.txt")
T.key(tree, "enter")
T.wait("the file in the active pane", function() return T.state(view).path == T.root .. "/notes.txt" end)
T.equal(#T.blocks("nvim.view"), 1, "Opening a file uses the active pane")
T.wait("its title, without mini.icons", function() return T.title(view) == "notes.txt" end)
T.focus(tree)
T.key(tree, "v")
T.new_block("nvim.view", { view })
T.pass("enter opens in the active pane, v in a split")

-- In one script, because separate commands can be too slow for a double click.
local function click(path, times)
  T.cli("do", "-s", T.sid, "-e", ([[
    for _ = 1, %d do
      for _, action in ipairs({ "press", "release" }) do
        assert(rex.call("block.event", { session_id = %q, block_id = %q,
          event = { type = "mouse", payload = { action = action, button = "left", x = 4, y = %d } } }))
      end
    end
  ]]):format(times or 1, T.sid, tree, row(path)))
end
T.focus(view)
T.ex(view, "edit notes.txt")
T.wait("the tree to follow", function() return T.state(tree).selected == T.root .. "/notes.txt" end)
for _ = 1, 2 do
  click(".gitignore")
  T.wait("the selection", function() return T.state(tree).selected == T.root .. "/.gitignore" end)
  vim.wait(700)
end
T.equal(T.state(view).path, T.root .. "/notes.txt", "The open file after two slow clicks")
T.equal(T.focused(), tree, "The focused pane after a click")
T.shows(tree, "v s split")
local known = T.blocks("nvim.view")
T.key(tree, "v")
local split = T.new_block("nvim.view", known)
T.wait("the clicked file in a split", function() return T.state(split).path == T.root .. "/.gitignore" end)
T.equal(T.state(view).path, T.root .. "/notes.txt", "The file beside it")
T.shows(tree, "a add")
T.ex(split, "close")
T.wait("the split to close", function() return #T.blocks("nvim.view") == #known end)
T.focus(view)
click("src")
row("src/one.txt")
click("src/one.txt", 2)
T.wait("a double click to open the file", function() return T.state(view).path == T.root .. "/src/one.txt" end)
T.wait("the focus", function() return T.focused() == view end)
T.pass("a click selects a file for the next key, a double click opens it")

T.ex(view, "edit src/deep/two.txt")
T.wait("the tree to follow", function() return T.state(tree).selected == T.root .. "/src/deep/two.txt" end)
T.wait("the screen", function() return T.screen(tree):find("▾ deep%s+two.txt") end)
T.pass("the tree reveals the file being edited")

T.write(T.root .. "/outside.txt", { "made by another program" })
row("outside.txt")
T.wait("its git status", function() return status("outside.txt") == "added" end)
T.write(T.root .. "/notes.txt", { "changed" })
T.wait("a changed file", function() return status("notes.txt") == "changed" end)
T.pass("outside changes and git status show up on their own")

select_row("notes.txt")
T.key(tree, "a")
T.type(tree, "new/file.txt")
T.key(tree, "enter")
T.wait("a new file", function() return uv.fs_stat(T.root .. "/new/file.txt") end)
row("new/file.txt")

T.ex(view, "edit notes.txt")
T.wait("the file", function() return T.state(view).path == T.root .. "/notes.txt" end)
select_row("notes.txt")
T.key(tree, "r")
T.key(tree, unpack(vim.fn["repeat"]({ "backspace" }, #"notes.txt")))
T.type(tree, "renamed.txt")
T.key(tree, "enter")
T.wait("the open buffer to follow the rename", function() return T.state(view).path == T.root .. "/renamed.txt" end)
assert(not read("notes.txt") and read("renamed.txt") == "changed")
T.type(view, "Iedited ")
T.key(view, "escape")
T.ex(view, "write")
T.wait("saving under the new name", function() return read("renamed.txt") == "edited changed" end)
assert(not read("notes.txt"), "The old name must not come back")

T.key(view, "x")
T.wait("an unsaved change", function() return T.state(view).modified end)
select_row("renamed.txt")
T.key(tree, "r")
T.type(tree, "x")
T.key(tree, "enter")
T.wait("a refusal", function() return message("Save renamed.txt first") end)
T.key(view, "u")

select_row("outside.txt")
T.key(tree, "r")
T.wait("the rename prompt", function() return T.screen(tree):find("rename:", 1, true) or T.screen(tree):find("outside.txt", 1, true) and not T.screen(tree):find("a add", 1, true) end)
T.key(tree, "escape")
T.wait("the prompt to close", function() return T.screen(tree):find("a add", 1, true) end)
T.key(tree, "d")
T.key(tree, "n")
vim.wait(200)
assert(read("outside.txt"), "Deleting asks first")
T.key(tree, "d")
T.key(tree, "y")
T.wait("the file to go", function() return not read("outside.txt") end)
T.pass("add, rename and delete, with open buffers following")

T.write(T.root .. "/gone.txt", { "x" })
T.ex(view, "let g:rex_trash = v:false")
T.wait("no trash", function() return T.lua("return vim.g.rex_trash == false") end)
select_row("gone.txt")
for _, answer in ipairs({ "n", "y" }) do
  T.key(tree, "d")
  T.key(tree, "y")
  T.wait("a second question", function() return T.screen(tree):find("erase gone.txt", 1, true) end)
  assert(read("gone.txt"), "Kept until the second answer")
  T.key(tree, answer)
  T.wait("the question to close", function() return not T.screen(tree):find("erase gone.txt", 1, true) end)
end
T.wait("the file to go", function() return not read("gone.txt") and not find("gone.txt") end)
T.pass("without a trash, deleting asks once more and says so")

-- Offering Rex's own drags would take the mouse away from the tree.
for _, block in ipairs(T.json("block", "ls", "-s", T.sid, "--json").blocks) do
  assert(block.block_id ~= tree or not block.drag, "The tree does not offer drags to Rex")
end
local function mouse(action, y, x)
  T.cli("api", "call", "-s", T.sid, "block.event", vim.json.encode({
    block_id = tree, event = { type = "mouse", payload = { action = action, button = "left", x = x or 3, y = y } } }))
end
mouse("press", row("renamed.txt"))
mouse("motion", row("src"))
T.wait("the target", function() return T.screen(tree):find("move to src", 1, true) end)
-- The background of each row, and whether the dragged name is next to the pointer.
local function look()
  local rows = {}
  for line in T.call(tree, "format", { format = "vt" }).content:gmatch("[^\r\n]+") do
    rows[#rows + 1] = { color = line:match("\27%[48;[%d;]+m"), label = line:find(" renamed.txt \27", 1, true) ~= nil }
  end
  return rows
end
mouse("motion", row("src/one.txt"))
T.wait("the name next to the pointer", function() return look()[row("src/one.txt") + 1].label end)
local rows = look()
local marked = rows[row("src") + 1].color
T.equal(rows[row("src/one.txt") + 1].color, marked, "The color of a file in the target folder")
assert(rows[row("new") + 1].color ~= marked, "Only the target folder is marked")
mouse("release", row("src"))
T.wait("the dragged file to move", function() return read("src/renamed.txt") and not read("renamed.txt") end)
T.wait("its buffer to follow", function() return T.state(view).path == T.root .. "/src/renamed.txt" end)

T.write(T.root .. "/stay.txt", { "stay" })
mouse("press", row("stay.txt"))
mouse("motion", row("src"))
T.key(tree, "escape")
mouse("release", row("src"))
mouse("press", row("stay.txt"))
mouse("motion", row("src"))
mouse("release", row("src"), 0)
vim.wait(300)
assert(read("stay.txt"), "Escape and leaving the tree cancel a drag")

mouse("press", row("stay.txt"))
T.write(T.root .. "/aaa.txt", { "new first row" })
row("aaa.txt")
mouse("release", row("src"))
T.wait("the pressed file to move, not the one now in its row", function() return read("src/stay.txt") and read("aaa.txt") end)
T.equal(T.state(view).path, T.root .. "/src/renamed.txt", "A drag is not a click")
T.pass("dragging inside the tree moves files, and can be cancelled")

local incoming = T.dir .. "/incoming"
T.write(incoming .. "/folder/inner.txt", { "from Finder" })
local bytes = "a\0b\255c"
local binary = assert(io.open(incoming .. "/sample #1.bin", "wb"))
binary:write(bytes)
binary:close()
T.call(tree, "drop", { at = { x = 3, y = row("src") }, items = {
  { kind = "directory", path = incoming .. "/folder" }, { kind = "file", path = incoming .. "/sample #1.bin" } } })
T.wait("copies", function() return read("src/folder/inner.txt") and uv.fs_stat(T.root .. "/src/sample #1.bin") end)
local copy = assert(io.open(T.root .. "/src/sample #1.bin", "rb"))
T.equal(copy:read("*a"), bytes, "Binary content")
copy:close()
assert(uv.fs_stat(incoming .. "/folder/inner.txt"), "The original stays")
T.write(incoming .. "/folder/inner.txt", { "do not replace" })
T.call(tree, "drop", { at = { x = 3, y = row("src") }, items = { { kind = "directory", path = incoming .. "/folder" } } })
T.wait("a conflict", function() return message("Exists: folder") end)
T.equal(read("src/folder/inner.txt"), "from Finder", "Existing files are kept")
T.pass("dropping from outside copies files and folders")

T.call(tree, "drop", { items = { { kind = "file", name = "laptop.txt", size = 3 } } })
T.wait("an explanation", function() return message("another computer") end)
T.key(tree, "u")
T.wait("Rex's file browser", function() return #T.blocks("fs.browser") == 1 end)
T.pass("a file from another computer is explained and handed to Rex's file browser")

local release = T.close_undoable(tree)
T.ex(view, "RexTree")
tree = T.new_block("nvim.tree", { tree }, 40, 16)
T.wait("the new tree to have focus", function() return T.focused() == tree end)
release()
T.write(T.root .. "/later.txt", { "later" })
row("later.txt")
T.ex(view, "edit src/one.txt")
T.wait("the new tree to follow the editor", function() return T.state(tree).selected == T.root .. "/src/one.txt" end)
T.ex(view, "RexTree")
T.wait("focus on the same tree", function() return T.focused() == tree end)
T.equal(#T.blocks("nvim.tree"), 1, "Number of trees")
T.pass("a tree closed in the app can be opened again at once")
