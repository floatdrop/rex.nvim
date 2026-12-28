-- nvim --clean -l demo.lua [path/to/rex]
-- Run against a private Rex server. All files edited here are fixtures.
local uv = vim.uv
local plugin = vim.fn.fnamemodify(arg[0], ":p:h")
local rex = vim.fn.exepath(arg[1] or "rex")
assert(rex ~= "", "Pass the path to the Rex preview executable")
local dir = assert(uv.fs_mkdtemp("/tmp/rex.nvim-XXXXXX"))
local endpoint = "unix://" .. dir .. "/server.sock"
local root = assert(uv.fs_realpath(dir)) .. "/project"
local server

local function cli(...)
  local cmd = { rex, "-S", endpoint, "--autostart=false", ... }
  local result = vim.system(cmd, { text = true }):wait(5000)
  assert(result.code == 0, result.stderr)
  return result.stdout
end

local function wait_for(description, check)
  assert(vim.wait(5000, check, 50), "Timed out waiting for " .. description)
end

local function demo()
  assert(uv.fs_symlink(plugin .. "/rex_nvim", dir .. "/rex_nvim"))
  vim.fn.writefile({
    'if rex.plugin then rex.plugin { name = "rex.nvim", command = {',
    ('  %q, "--clean", "-i", "NONE", "-l", rex.fs.script_dir() .. "/rex_nvim/host.lua", %q'):format(vim.v.progpath, rex),
    '} } end',
  }, dir .. "/init.lua")
  vim.fn.mkdir(root .. "/src", "p")
  local lines = { "hello", "second line" }
  for i = 3, 32 do lines[i] = "line " .. i end
  vim.fn.writefile(lines, root .. "/src/hello.txt")
  vim.fn.writefile({ "other buffer" }, root .. "/other.txt")

  local config = vim.json.decode(cli("config", "check", dir .. "/init.lua", "--json"))
  if not (config.plugins and config.plugins[1]) then
    error("Lua block plugins required. Run nvim --clean -l demo.lua /path/to/rex-1.1.0-preview.4/rex", 0)
  end
  server = vim.system({
    rex, "server", "run", "--listen", endpoint, "--restore=false",
    "--config", dir .. "/init.lua", "--state-dir", dir .. "/state", "--log-level", "warn",
  }, { env = { XDG_STATE_HOME = dir .. "/state", XDG_DATA_HOME = dir .. "/data" } })
  wait_for("the private server", function() return uv.fs_stat(dir .. "/server.sock") ~= nil end)
  wait_for("rex.nvim", function()
    return cli("block", "types", "--json"):find("dev.floatdrop.rex.nvim.tree", 1, true) ~= nil
  end)

  local session = vim.json.decode(cli("new", "rex-nvim-demo", "--shell=none", "--json", "--", "/bin/cat"))
  local sid = session.session_id
  local anchor = session.initial_windows[1].block_ids[1]
  local tree, main = unpack(vim.json.decode(cli("do", "-s", sid, "-b", anchor, plugin .. "/open.lua",
    "root=" .. root, "clean=true", "--json")).block_ids)

  local function resize(id, columns)
    cli("block", "call", "-s", sid, "-b", id, "resize", vim.json.encode({ columns = columns, rows = 10 }))
  end
  local function state(id)
    return vim.json.decode(cli("block", "call", "-s", sid, "-b", id, "state"))
  end
  local function key(id, value)
    cli("send-key", "-s", sid, "-b", id, value)
  end
  local function screen(id)
    return cli("capture", "-s", sid, "-b", id, "--trim")
  end
  local function drop_files(paths, row)
    local items = {}
    for _, path in ipairs(paths) do
      items[#items + 1] = { kind = "file", path = path }
    end
    local at = row and { x = 3, y = row } or nil
    cli("block", "call", "-s", sid, "-b", tree, "drop", vim.json.encode({ at = at, items = items }))
  end
  local function event(id, kind, payload)
    cli("api", "call", "-s", sid, "block.event", vim.json.encode({
      block_id = id, event = { type = kind, payload = payload },
    }))
  end
  local function mouse(id, action, x, y)
    event(id, "mouse", { action = action, button = "left", x = x, y = y })
  end
  local function open(keyname, width)
    key(tree, keyname)
    local id
    wait_for("the editor pane", function()
      local layout = vim.json.decode(cli("api", "call", "-s", sid, "session.view"))
      for _, window in ipairs(layout.windows) do
        if window.window_id == layout.active_window_id then id = window.focused_block_id end
      end
      return id and id ~= tree
    end)
    resize(id, width)
    wait_for("the Neovim grid", function() return state(id).width == width end)
    return id
  end

  resize(tree, 32)
  mouse(tree, "press", 3, 0)
  mouse(tree, "release", 3, 0)
  wait_for("the expanded tree", function() return screen(tree):find("hello.txt", 1, true) end)
  key(tree, "j")
  local a = open("enter", 40)
  assert(a == main)
  wait_for("the opened file", function() return state(a).path == root .. "/src/hello.txt" end)
  cli("focus", "-s", sid, tree)
  local b = open("v", 52)
  cli("focus", "-s", sid, tree)
  key(tree, "j")
  local c = open("t", 64)
  local first, second, other = state(a), state(b), state(c)
  assert(first.pid == second.pid and first.pid == other.pid)
  assert(first.buffer == second.buffer and first.buffer ~= other.buffer)
  assert(first.window ~= second.window and first.grid ~= second.grid)
  print("rex.nvim   PID   Window   Grid   Buffer   Columns   File")
  for _, view in ipairs({ first, second, other }) do
    print(("%14d %8d %6d %8d %9d   %s"):format(view.pid, view.window, view.grid,
      view.buffer, view.width, vim.fs.basename(view.path)))
  end

  cli("focus", "-s", sid, a)
  wait_for("focus", function() return state(a).active end)
  key(a, "shift+g")
  wait_for("the last line", function() return state(a).cursor[1] == #lines end)
  assert(state(b).cursor[1] == 1, "The second view should retain its own cursor")
  key(a, "g")
  key(a, "g")
  wait_for("gg", function() return state(a).cursor[1] == 1 end)
  cli("send", "-s", sid, "-b", a, "Ishared ")
  key(a, "escape")
  wait_for("the shared edit", function() return screen(b):match("^shared hello") end)
  assert(state(b).modified and not state(c).modified and screen(c):match("^other buffer"))
  print("Edit in window A, read in B: " .. screen(b):match("^[^\n]+"))
  cli("focus", "-s", sid, b)
  key(b, "u")
  wait_for("undo", function() return screen(a):match("^hello") end)
  assert(not state(a).modified)
  print("Undo in window B, read in A: " .. screen(a):match("^[^\n]+"))

  mouse(b, "press", 1, 1)
  wait_for("mouse positioning", function() return state(b).cursor[1] == 2 end)
  mouse(b, "motion", 5, 1)
  wait_for("mouse selection", function() return state(b).mode == "v" end)
  mouse(b, "release", 5, 1)
  key(b, "escape")
  event(b, "wheel", { x = 4, y = 2, delta_y = 3 })
  wait_for("wheel scrolling", function() return not screen(b):match("^hello") end)
  print("Mouse: click, selection and scroll passed")

  local drag = vim.json.decode(cli("block", "call", "-s", sid, "-b", tree, "drag",
    vim.json.encode({ at = { x = 4, y = 2 } })))
  assert(drag.items[1].name == "other.txt")
  cli("block", "call", "-s", sid, "-b", b, "drop", vim.json.encode(drag))
  wait_for("file drop", function() return state(b).buffer == state(c).buffer end)
  assert(state(a).buffer == first.buffer)
  cli("block", "call", "-s", sid, "-b", a, "drop", vim.json.encode({
    at = { x = 2, y = 1 },
    items = { { kind = "data", mime = "text/plain", data = vim.base64.encode("DROP") } },
  }))
  wait_for("text drop on the second line", function() return screen(a):match("^hello\n[^\n]*DROP") end)
  key(a, "u")
  wait_for("clean buffers", function() return not state(a).modified end)
  print("Drag and drop: tree file and plain text passed")

  local incoming = dir .. "/incoming"
  vim.fn.mkdir(incoming)
  local binary = incoming .. "/sample #1.bin"
  local bytes = "a\0b\255c"
  local file = assert(io.open(binary, "wb"))
  file:write(bytes)
  file:close()
  local note = incoming .. "/copy.txt"
  vim.fn.writefile({ "from Finder" }, note)
  drop_files({ binary, note }, 0)
  wait_for("the copied files", function() return screen(tree):find("sample #1.bin", 1, true) end)
  for _, name in ipairs({ binary, root .. "/src/sample #1.bin" }) do
    local copy = assert(io.open(name, "rb"))
    assert(copy:read("*a") == bytes)
    copy:close()
  end
  assert(vim.fn.readfile(root .. "/src/copy.txt")[1] == "from Finder")
  drop_files({ note }, 7)
  assert(vim.fn.readfile(root .. "/copy.txt")[1] == "from Finder")
  vim.fn.writefile({ "do not replace" }, note)
  drop_files({ note })
  assert(vim.fn.readfile(root .. "/copy.txt")[1] == "from Finder")
  assert(state(a).buffer == first.buffer and state(b).buffer == other.buffer)
  local function pane_count()
    local blocks = vim.json.decode(cli("api", "call", "-s", sid, "session.list_blocks")).blocks
    local count = 0
    for _, block in ipairs(blocks) do
      if block.flavor == "dev.floatdrop.rex.nvim.view" then count = count + 1 end
    end
    return count
  end
  assert(pane_count() == 3, "Dropping files on the tree must not open another pane")
  print("Tree drop: copied binary and text files, kept originals and skipped conflicts")

  cli("focus", "-s", sid, tree)
  local d = open("enter", 48)
  assert(state(d).path == root .. "/copy.txt" and pane_count() == 4)
  cli("focus", "-s", sid, tree)
  assert(open("enter", 48) == d and pane_count() == 4)
  cli("focus", "-s", sid, a)
  cli("send", "-s", sid, "-b", a, ":set showtabline=2 tabline=DuplicateTabs")
  key(a, "enter")
  key(a, "g")
  key(a, "g")
  wait_for("input after tabline update", function() return state(a).cursor[1] == 1 and screen(a):match("^hello\n") end)
  assert(screen(a):match("^hello\n"), "The main view must not show a duplicate tabline")
  print("Tree open: separate panes, repeat opens focus the same pane, tabline hidden")
end

local ok, err = pcall(demo)
if server then
  if not server:is_closing() then server:kill(15) end
  local result = server:wait(5000)
  if not ok then io.stderr:write(result.stderr or "") end
end
vim.fn.delete(dir, "rf")
if not ok then
  io.stderr:write(tostring(err) .. "\n")
  os.exit(1)
end
