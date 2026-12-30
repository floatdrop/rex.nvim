-- nvim --clean -l tests/run.lua [suite ...]     REX=/path/to/rex to pick a build
-- As many suites run at the same time as there are cores, each against its own
-- private Rex server with its own configuration, state and data folders. Nothing
-- of yours is touched.
local uv = vim.uv
local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local rex = vim.fn.exepath(vim.env.REX or "rex")
assert(rex ~= "", "rex not found. Set REX to its path")

if arg[1] ~= "--child" then
  local names = #arg > 0 and { unpack(arg) } or {}
  if #names == 0 then
    for name in vim.fs.dir(here .. "/suites") do names[#names + 1] = name:gsub("%.lua$", "") end
    table.sort(names)
  end
  local started, jobs, failed = uv.now(), {}, false
  local running, cores = 0, uv.available_parallelism()
  for _, name in ipairs(names) do
    vim.wait(math.huge, function() return running < cores end, 50)
    running = running + 1
    jobs[name] = vim.system({ vim.v.progpath, "--clean", "-i", "NONE", "-l", arg[0], "--child", name },
      { text = true, timeout = 100000 }, function() running = running - 1 end)
  end
  for _, name in ipairs(names) do
    local result = jobs[name]:wait()
    failed = failed or result.code ~= 0
    io.stdout:write(("%s %s\n%s"):format(result.code == 0 and "PASS" or "FAIL", name, result.stdout))
    if result.code ~= 0 then io.stdout:write(result.stderr, "\n") end
  end
  uv.update_time()
  io.stdout:write(("%.0f s\n"):format((uv.now() - started) / 1000))
  os.exit(failed and 1 or 0)
end

local T = { root = nil }
local dir = assert(uv.fs_mkdtemp("/tmp/rex.nvim-XXXXXX"))
dir = assert(uv.fs_realpath(dir))
local endpoint = "unix://" .. dir .. "/server.sock"
T.dir, T.root, T.here, T.clients = dir, dir .. "/project", here, {}
vim.fn.mkdir(T.root, "p")

local function clean_env()
  local env = vim.fn.environ()
  for name in pairs(env) do
    if name:match("^REX_") or name:match("^NVIM") or name:match("^VIM") then env[name] = nil end
  end
  for name, folder in pairs({ CONFIG = "config", STATE = "state", DATA = "data", CACHE = "cache" }) do
    env["XDG_" .. name .. "_HOME"] = dir .. "/" .. folder
  end
  return env
end

function T.try(...)
  local result = vim.system({ rex, "-S", endpoint, "--autostart=false", ... },
    { text = true, env = clean_env(), clear_env = true }):wait(10000)
  return result.code == 0, result.code == 0 and result.stdout or result.stderr
end

function T.cli(...)
  local ok, out = T.try(...)
  if not ok then error(table.concat({ ... }, " ") .. "\n" .. out, 2) end
  return out
end

--- Run a script as a client that stays attached to the session, like the app.
local function attach(code)
  local out = {}
  local client = vim.system({ rex, "-S", endpoint, "--autostart=false", "do", "-s", T.sid, "--for", "30s", "-e", code },
    { env = clean_env(), clear_env = true, stdout = function(_, data) out[#out + 1] = data end })
  T.clients[#T.clients + 1] = client
  return client, function() return table.concat(out) end
end

--- Close a pane or a tab the way the app does. Rex holds it for undo while the
--- client that closed it stays attached. Returns the function that ends that,
--- or that undoes the close if its argument is true.
function T.close_undoable(id)
  local tab = id:match("^window:")
  local undo = T.dir .. "/undo-" .. #T.clients
  local client = attach(([[
    assert(rex.call(%q, { session_id = %q, %s = %q, undoable_for_secs = 60 }))
    for _ = 1, 300 do
      if rex.fs.exists(%q) then assert(rex.call("client.undo_close", {})) rex.sleep(30) end
      rex.sleep(0.1)
    end
  ]]):format(tab and "session.close_window" or "block.close", T.sid, tab and "window_id" or "block_id", id, undo))
  T.wait("it to close", function() return not T.cli("block", "ls", "-s", T.sid, "--json"):find(id, 1, true) end)
  return function(back)
    if back then return T.write(undo, {}) end
    client:kill("sigterm")
    client:wait(5000)
  end
end

--- Show a pane in a stand-in for the app. Returns a function that lists the
--- actions the app was asked to perform.
function T.app(id)
  local _, output = attach(([[
    rex.on("client_perform_requested", function(_, event)
      print("ASKED " .. rex.json.encode({ action = event.action, args = event.args }))
      rex.call("client.reply", { call_id = event.call_id, result = true })
    end)
    assert(rex.call("session.own_block", { session_id = %q, block_ids = { %q } }))
    print("READY")
  ]]):format(T.sid, id))
  T.wait("the app", function() return output():find("READY", 1, true) end)
  return function()
    local asked = {}
    for line in output():gmatch("ASKED ([^\n]+)") do asked[#asked + 1] = vim.json.decode(line) end
    return asked
  end
end

function T.json(...) return vim.json.decode(T.cli(...)) end

function T.wait(what, check, timeout)
  local last
  if vim.wait(timeout or 6000, function()
    local ok, value = pcall(check)
    last = value
    return ok and value
  end, 40) then return last end
  error("Timed out waiting for " .. what .. (type(last) == "string" and (": " .. last) or ""), 2)
end

function T.equal(actual, expected, what)
  if not vim.deep_equal(actual, expected) then
    error(("%s: expected %s, got %s"):format(what, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

function T.pass(text) io.stdout:write("  ", text, "\n") end

function T.write(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile(lines, path)
end

function T.start()
  T.server = vim.system({
    rex, "server", "run", "--listen", endpoint, "--config", dir .. "/init.lua", "--state-dir", dir .. "/rex",
    "--log-level", "warn",
  }, { env = clean_env(), clear_env = true, stderr = function(_, data)
    if data then T.log = (T.log or "") .. data end
  end })
  T.wait("rex.nvim", function() return T.cli("block", "types"):find("rex.nvim.tree", 1, true) end, 10000)
end

--- Open a tab with a shell. The private server does not set REX_SERVER in its
--- panes, and without it "rex" in there would talk to your own server.
function T.shell(cwd, ...)
  local known = T.blocks("terminal.shell")
  T.cli("api", "call", "-s", T.sid, "session.new_window", vim.json.encode({ session_id = T.sid, layout = { block = {
    flavor = "com.superlogical.terminal.shell",
    options = { command = { "/usr/bin/env", "REX_SERVER=" .. endpoint, ... }, cwd = cwd },
  } } }))
  return T.new_block("terminal.shell", known, 100, 20)
end

--- Open a tab with a stand-in for an agent. Rex starts programs from a login
--- shell, and until that is gone the pane counts as one.
function T.agent()
  local id = T.shell(T.root, "/bin/cat")
  T.wait("the agent", function() return T.call(id, "process").foreground.name == "cat" end)
  return id
end

function T.stop()
  T.server:kill(15)
  T.server:wait(5000)
end

function T.session()
  local session = T.json("new", "test", "--shell=none", "--json", "--", "/bin/cat")
  T.sid, T.anchor = session.session_id, session.initial_windows[1].block_ids[1]
end

function T.call(id, method, args)
  return vim.json.decode(T.cli("block", "call", "-s", T.sid, "-b", id, method, vim.json.encode(args or vim.empty_dict())))
end

function T.resize(id, columns, rows) T.call(id, "resize", { columns = columns, rows = rows }) end
function T.state(id) return T.call(id, "state") end
function T.title(id) return T.call(id, "title").title end
function T.screen(id) return T.cli("capture", "-s", T.sid, "-b", id, "--trim") end
function T.key(id, ...)
  for i, key in ipairs({ ... }) do
    local ok, err = T.try("send-key", "-s", T.sid, "-b", id, key)
    -- The last one can close the pane before rex is done with it.
    if not ok and not (i == select("#", ...) and err:find("block not found", 1, true)) then error(err, 2) end
  end
end
function T.type(id, text) T.cli("send", "-s", T.sid, "-b", id, "--", text) end
function T.focus(id) T.cli("focus", "-s", T.sid, id) end

function T.ex(id, command)
  T.type(id, ":" .. command)
  T.key(id, "enter")
end

function T.view() return T.json("api", "call", "-s", T.sid, "session.view") end

function T.focused()
  local view = T.view()
  for _, window in ipairs(view.windows) do
    if window.window_id == view.active_window_id then return window.focused_block_id, window end
  end
end

function T.blocks(flavor)
  local ids = {}
  for _, block in ipairs(T.json("api", "call", "-s", T.sid, "session.list_blocks").blocks) do
    if block.flavor:find(flavor, 1, true) then ids[#ids + 1] = block.block_id end
  end
  return ids
end

--- Wait for a block that is not in `known`, give it a size, and return it.
function T.new_block(flavor, known, columns, rows, timeout)
  local id = T.wait("a new " .. flavor, function()
    for _, block in ipairs(T.blocks(flavor)) do
      if not vim.tbl_contains(known, block) then return block end
    end
  end)
  T.resize(id, columns or 60, rows or 12)
  if flavor == "nvim.view" then T.wait("its window", function() return T.state(id).window end, timeout) end
  return id
end

function T.open(bundled)
  local result = T.json("do", "-s", T.sid, "-b", T.anchor, "open_project", "root=" .. T.root,
    "clean=" .. tostring(not bundled), "--json")
  result = result.result or result
  if result.tree then T.resize(result.tree, 40, 16) end
  T.resize(result.view, bundled and 120 or 60, bundled and 30 or 12)
  T.wait("the editor", function() return T.state(result.view).window end, bundled and 80000 or 10000)
  return result
end

--- Evaluate Lua in the project's Neovim without going through a pane.
function T.lua(code)
  for name in vim.fs.dir(dir .. "/state/rex.nvim") do
    if name:match("%.sock$") then
      local out = vim.fn.tempname()
      local chunk = ("vim.fn.writefile({ vim.json.encode({ (function() %s end)() }) }, %q)"):format(code, out)
      local result = vim.system({ vim.v.progpath, "--clean", "--headless", "--server", dir .. "/state/rex.nvim/" .. name,
        "--remote-expr", "luaeval('assert(loadstring(_A))()', " .. vim.fn.string(chunk) .. ")" }, { text = true }):wait(5000)
      assert(result.code == 0, result.stderr)
      return vim.json.decode(vim.fn.readfile(out)[1])[1]
    end
  end
end

function T.git(...)
  local result = vim.system({ "git", "-C", T.root, "-c", "user.name=Test", "-c", "user.email=test@example.com",
    "-c", "commit.gpgsign=false", ... }, { text = true }):wait()
  assert(result.code == 0, result.stderr)
end

--- Ask for a review from a pane. Returns its result, or nil and the error.
function T.review(from, ...)
  local ok, out = T.try("do", "-s", T.sid, "-b", from, "review", "path=" .. T.root, "--json", ...)
  if not ok then return nil, out end
  out = vim.json.decode(out)
  return out.result or out
end

--- The panes of a new review: the list and the changed file.
function T.review_panes(known)
  known = vim.list_extend({}, known)
  local list = T.wait("a pane", function()
    for _, id in ipairs(T.blocks("nvim.view")) do if not vim.tbl_contains(known, id) then return id end end
  end)
  T.resize(list, 40, 20)
  T.wait("the list", function() return T.title(list):find("Changed files", 1, true) end, 80000)
  known[#known + 1] = list
  return list, T.new_block("nvim.view", known, 70, 20)
end

--- Focus the file of a review and wait for the keys of review.nvim, which come a
--- moment after its windows and after every change of the file.
function T.review_keys(id)
  T.focus(id)
  T.wait("the focus", function() return T.state(id).active end)
  local pid = T.pid(id)
  T.wait("the keys of the review", function()
    for name in vim.fs.dir(dir .. "/state/rex.nvim") do
      local result = name:match("%.sock$") and vim.system({ vim.v.progpath, "--clean", "--headless", "--server",
        dir .. "/state/rex.nvim/" .. name, "--remote-expr", 'getpid() . " " . empty(maparg("i", "n", 0, 1))' },
        { text = true }):wait(5000)
      if result and vim.trim(result.stdout .. result.stderr) == pid .. " 0" then return true end
    end
  end, 15000)
end

--- Comment on the line of the cursor in a review.
function T.comment(id, text)
  T.review_keys(id)
  T.key(id, "i")
  T.shows(id, "Suggestion")
  T.type(id, text)
  T.key(id, "ctrl+s")
  T.wait("the comment", function()
    local screen = T.screen(id)
    return screen:find(text, 1, true) and screen:find("NORMAL", 1, true) and not screen:find("TAB to switch", 1, true)
  end)
end

--- Open the project and run Ex commands. Returns the panes and the process ID.
function T.open_with(...)
  local tab = T.open()
  for _, command in ipairs({ ... }) do T.ex(tab.view, command) end
  vim.wait(150)
  return tab, T.pid(tab.view)
end

--- Type at the start of a file and leave it unsaved.
function T.edit(view, path, text)
  T.ex(view, "edit " .. path)
  T.wait(path, function() return T.state(view).path == path end)
  T.type(view, "I" .. text)
  T.key(view, "escape")
  T.wait("the edit", function() return T.state(view).modified end)
end

function T.shows(view, text) T.wait(text, function() return T.screen(view):find(text, 1, true) end) end
function T.ends(pid, what) T.wait(what or "Neovim to quit", function() return not T.alive(pid) end, 10000) end

function T.pid(id) return T.state(id).pid end
function T.alive(pid) return uv.kill(pid, 0) == 0 end

vim.fn.writefile({
  ('require("rex_nvim") { nvim = %q, rex = %q }'):format(vim.v.progpath, rex),
}, dir .. "/init.lua")
-- Installed as the README says, next to Rex's init.lua.
assert(uv.fs_symlink(vim.fs.dirname(here), dir .. "/rex_nvim"))

local ok, err = xpcall(function()
  T.start()
  T.session()
  assert(loadfile(arg[2]:match("^/") and arg[2] or here .. "/suites/" .. arg[2] .. ".lua"))(T)
end, debug.traceback)
if not ok and T.sid then
  local listed, blocks = pcall(T.json, "api", "call", "-s", T.sid, "session.list_blocks")
  for _, block in ipairs(listed and blocks.blocks or {}) do
    if block.window_id and block.flavor:find("floatdrop") then
      local _, screen = pcall(T.screen, block.block_id)
      err = ("%s\n--- %s %s\n%s"):format(err, block.flavor:match("[^.]+$"), block.block_id:sub(-6), screen:gsub("\n~?%s*%f[\n]", ""))
    end
  end
  err = err .. "\nfocused " .. tostring(select(2, pcall(T.focused)))
end
for _, client in ipairs(T.clients) do client:kill("sigterm") end
if T.server then pcall(T.stop) end
-- The editors are detached on purpose, so stopping the server leaves them.
vim.system({ "pkill", "-f", dir .. "/state/rex.nvim/" }):wait(2000)
if not ok then
  io.stderr:write(err, "\n", (T.log or ""):sub(-3000), "\n")
  if vim.env.KEEP then io.stderr:write("Kept ", dir, "\n") os.exit(1) end
end
vim.fn.delete(dir, "rf")
os.exit(ok and 0 or 1)
