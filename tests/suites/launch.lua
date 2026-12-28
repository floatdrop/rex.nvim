local T = ...
vim.fn.mkdir(T.root .. "/.git", "p")
T.write(T.root .. "/one.txt", { "one" })
T.write(T.root .. "/src/two words.txt", { "two" })
T.write(T.root .. "/src/three.txt", { "three" })

local function open(session, pane, ...)
  local out = T.json("do", "-s", session, "-b", pane, "open_project", "clean=true", "--json", ...)
  return out.result or out
end
local function shows(view, path)
  T.wait(path .. " in the pane", function() return T.state(view).path == T.root .. "/" .. path end)
end

-- Without an answer from the app, it would stay on the tab with the shell.
local function window_of(id)
  for _, block in ipairs(T.json("api", "call", "-s", T.sid, "session.list_blocks").blocks) do
    if block.block_id == id then return block.window_id end
  end
end
local function switched(asked, count, view)
  T.wait("the app to be asked to switch", function() return #asked() == count end)
  T.equal(asked()[count], { action = "session.select", args = { session_id = T.sid, window_id = window_of(view) } }, "Request")
end

local asked = T.app(T.anchor)
local first = open(T.sid, T.anchor, "path=" .. T.root .. "/src/two words.txt")
T.resize(first.tree, 40, 16)
T.resize(first.view, 60, 12)
shows(first.view, "src/two words.txt")
T.equal(T.state(first.tree).root, T.root, "The project of the file")
switched(asked, 1, first.view)
T.pass("opening a file opens its project, and the app switches to it")

local function check(...)
  local shell = T.shell(T.root .. "/src", ...)
  local asked = T.app(shell)
  -- The shell need not be the focused pane.
  T.focus(first.tree)
  local function run(line)
    T.type(shell, line)
    T.key(shell, "enter")
  end
  run(". '" .. T.dir .. "/rex_nvim/nvim.sh'")
  run("nvim three.txt")
  shows(first.view, "src/three.txt")
  T.wait("the editor to have focus", function() return T.focused() == first.view end)
  switched(asked, 1, first.view)
  run("nvim ../new.txt")
  shows(first.view, "new.txt")
  T.focus(first.tree)
  run("nvim")
  T.wait("the editor to have focus again", function() return T.focused() == first.view end)
  T.equal(T.state(first.view).path, T.root .. "/new.txt", "The file stays")
  T.equal(#T.blocks("nvim.view"), 1, "Number of editor panes")
  run("nvim --version | head -1; nvim --clean --headless +'echo 6*7' +q")
  T.wait("plain Neovim", function()
    local screen = T.screen(shell)
    return screen:find("NVIM v", 1, true) and screen:find("\n42", 1, true)
  end)
end
check("/bin/bash", "--norc", "-i")
if vim.fn.executable("/bin/zsh") == 1 then check("/bin/zsh", "-f", "-i") end
T.pass("nvim in a Rex shell uses the open project, and stays plain Neovim with options")

-- Two sessions on one Neovim. The focus of each is separate, Neovim's is not.
local other = T.json("new", "elsewhere", "--json")
local sid, pane = other.session_id, other.initial_windows[1].block_ids[1]
local second = open(sid, pane, "path=" .. T.root .. "/one.txt")
local main = T.sid
-- Opening a project takes the focus, so let that finish before typing elsewhere.
T.sid = sid
T.resize(second.view, 60, 12)
shows(second.view, "one.txt")
T.sid = main
T.ex(first.view, "edit src/three.txt")
shows(first.view, "src/three.txt")
T.sid = sid
T.type(second.view, "Asecond")
T.key(second.view, "escape")
T.wait("text in the second", function() return T.screen(second.view):find("onesecond", 1, true) end)
T.sid = main
T.type(first.view, "Afirst")
T.key(first.view, "escape")
T.wait("text in the first", function() return T.screen(first.view):find("threefirst", 1, true) end)
T.sid = sid
T.equal(T.screen(second.view):find("first", 1, true), nil, "Text in the other session's file")
T.sid = main
T.pass("typing goes to the right file when two sessions show one project")

local release = T.close_undoable(first.view)
local again = open(T.sid, T.anchor)
release()
assert(again.view ~= first.view, "A closed pane is not used again")
T.pass("a project whose pane was closed opens in a new tab")
