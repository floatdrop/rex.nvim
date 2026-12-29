-- Use the bundled configuration, including a real Neo-tree in each shell.
local T = ...
local cwd = T.root .. "/src"
vim.fn.mkdir(T.root .. "/.git", "p")
T.write(cwd .. "/two words.txt", { "two" })

local function run(shell, line)
  T.type(shell, line)
  T.key(shell, "enter")
end

local function terminal(...)
  local shell = T.shell(cwd, ...)
  run(shell, ". '" .. T.dir .. "/rex_nvim/nvim.sh'; before=$$")
  return shell
end

local function location(id)
  for _, window in ipairs(T.view().windows) do
    for _, layer in ipairs(window.layers) do
      for _, block in ipairs(layer.blocks) do
        if block.block_id == id then return window.window_id, layer end
      end
    end
  end
end

local function launch(shell, command)
  local original, source = location(shell)
  local count = #T.view().windows
  local trees, views = T.blocks("nvim.tree"), T.blocks("nvim.view")
  local marker = vim.fn.tempname()
  run(shell, command .. ' && echo "$before:$$:$PWD" > ' .. marker)
  local tree = T.new_block("nvim.tree", trees, 40, 16)
  local view = T.new_block("nvim.view", views, 80, 18, 80000)
  local window, layer = location(view)
  T.equal(window, original, "The calling tab")
  T.equal(#T.view().windows, count, "No new tab")
  T.equal(layer.kind, "tiled", "Not a floating layer")
  T.equal(layer.layer_id, source.layer_id, "The original layout")
  T.equal(select(2, location(tree)).layer_id, layer.layer_id, "The tree is tiled too")
  T.equal(location(shell), nil, "The shell takes no space")
  T.wait("Neo-tree", function() return T.state(tree).filetype == "neo-tree" end)
  T.equal(T.state(tree).root, T.root, "The project root")
  T.equal(T.pid(tree), T.pid(view), "The tree runs in the project Neovim")
  T.wait("focus on the editor", function() return T.focused() == view end)
  T.equal(vim.uv.fs_stat(marker), nil, "The shell waits")
  return view, function()
    T.wait("the shell to resume", function() return T.focused() == shell and vim.fn.getfsize(marker) > 0 end)
    local before, after, dir = vim.fn.readfile(marker)[1]:match("^(%d+):(%d+):(.+)$")
    vim.uv.fs_unlink(marker)
    T.equal({ after, dir }, { before, cwd }, "The original shell, variable and working directory")
    T.equal(location(shell), original, "The shell is back in its own tab")
    T.wait("the tree to close", function() return not location(tree) end)
  end, marker, tree
end

local bash = terminal("/bin/bash", "--norc", "-i")
local asked = T.app(bash)
T.focus(T.anchor) -- The calling shell need not be the focused pane.
local first, back = launch(bash, 'nvim "two words.txt"')
T.shows(first, "two")
T.wait("the app to select the shell's tab", function()
  return asked()[1] and asked()[1].args.window_id == location(first)
end)
T.pass("nvim FILE replaces the calling pane with tiles and waits")

local other = vim.fn.executable("/bin/zsh") == 1 and terminal("/bin/zsh", "-f", "-i")
  or terminal("/bin/bash", "--norc", "-i")
-- Put another pane above the shell. Its size, contents and split should not change.
T.cli("api", "call", "-s", T.sid, "session.new_split", vim.json.encode({
  anchor_id = other, direction = "vertical", side = "before", ratio = 0.37,
  layout = { block = { flavor = "com.superlogical.terminal.shell", options = { command = { "/bin/cat" } } } },
}))
local before = select(2, location(other)).layout
local second, resume, marker, tree = launch(other, 'nvim "' .. cwd .. '/two words.txt"')
local during = select(2, location(second)).layout.split
T.equal(during.split_id, before.split.split_id, "The surrounding split")
T.equal(during.before, before.split.before, "The neighboring pane")
T.equal(during.after.rect, before.split.after.rect, "The shell's exact space")
T.equal(during.after.split.before.block_id, tree, "Tree on the left")
T.equal(during.after.split.after.block_id, second, "Editor on the right")
T.equal(T.pid(second), T.pid(first), "One Neovim")
T.type(second, "A shared")
T.key(second, "escape")
T.shows(first, "two shared")
T.ex(second, "vsplit new.txt")
local split = T.new_block("nvim.view", { first, second })
T.equal(select(2, location(split)).layer_id, select(2, location(second)).layer_id, "Split in the same layout")
T.ex(split, "q")
T.wait("focus back on the file", function() return T.focused() == second end)
T.equal(vim.uv.fs_stat(marker), nil, "The shell waits through splits")
T.ex(second, "q")
resume()
T.equal(select(2, location(other)).layout, before, "The entire original layout")
T.shows(first, "two shared")
T.pass("another shell gets its own view with shared edits; :q returns only to that shell")

local third, done = launch(other, "nvim")
local release = T.close_undoable(third)
done()
release()
T.pass("closing the last view in Rex returns to the shell before undo expires")

local fourth, restored, _, sidebar = launch(other, "nvim .")
local release_tree = T.close_undoable(sidebar)
local release_view = T.close_undoable(fourth)
restored()
local recovered = select(2, location(other)).layout.split
T.equal(recovered.before, before.split.before, "The neighbor after Rex removed the split")
T.equal(recovered.after, before.split.after, "The shell after Rex removed the split")
release_tree()
release_view()
T.pass("closing both tiles in Rex rebuilds the shell's slot")

run(other, "nvim --version | head -1; nvim --clean --headless +'echo 6*7' +q")
T.wait("plain Neovim", function()
  local screen = T.screen(other)
  return screen:find("NVIM v", 1, true) and screen:find("\n42", 1, true)
end)
T.pass("options still run plain Neovim")

T.focus(first)
local pid = T.pid(first)
local function told()
  return select(2, T.screen(bash):gsub("Unsaved changes in two words.txt are kept", ""))
end
T.ex(first, "q")
back()
T.equal(told(), 1, "Lines about unsaved changes")
T.ends(pid)
T.equal(vim.fn.readfile(cwd .. "/two words.txt"), { "two" }, "The file on disk")
T.pass("closing the final editor says that unsaved changes are kept")

local kept, discarded = launch(bash, "nvim")
pid = T.pid(kept)
T.ex(kept, "buffer two\\ words.txt")
T.shows(kept, "two shared")
T.ex(kept, "q!")
discarded()
T.equal(told(), 1, "Lines about unsaved changes after :q!")
T.ends(pid)
T.equal(vim.fn.glob(T.dir .. "/state/rex.nvim/*.unsaved*"), "", "Files left behind")
T.pass(":q! throws them away")

local view, leave, _, files = launch(bash, "nvim ..")
local release_files = T.close_undoable(files)
T.ex(view, "tabedit other.txt")
local sibling = T.new_block("nvim.view", { view })
T.focus(view)
T.wait("focus on the original view", function() return T.state(view).active end)
T.ex(view, "q")
leave()
release_files()
T.equal(T.state(sibling).path, T.root .. "/other.txt", "The separate tab stays open")
T.focus(sibling)
T.ex(sibling, "qa")
T.wait("all project panes to close", function() return #T.blocks("nvim.view") == 0 end)
T.pass(":q restores the shell even without a tree and with :tabedit still open")
