-- nvim --clean -l tests/run.lua [suite ...]     REX=/path/to/rex to pick a build
-- Suites run at the same time, each against its own private Rex server with
-- its own configuration, state and data folders. Nothing of yours is touched.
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
  for _, name in ipairs(names) do
    jobs[name] = vim.system({ vim.v.progpath, "--clean", "-i", "NONE", "-l", arg[0], "--child", name },
      { text = true, timeout = 100000 })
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
T.dir, T.root = dir, dir .. "/project"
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
    rex, "server", "run", "--listen", endpoint, "--config", dir .. "/rex.lua", "--state-dir", dir .. "/rex",
    "--log-level", "warn",
  }, { env = clean_env(), clear_env = true, stderr = function(_, data)
    if data then T.log = (T.log or "") .. data end
  end })
  T.wait("rex.nvim", function() return T.cli("block", "types"):find("rex.nvim.tree", 1, true) end, 10000)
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
function T.screen(id) return T.cli("capture", "-s", T.sid, "-b", id, "--trim") end
function T.key(id, ...) for _, key in ipairs({ ... }) do T.cli("send-key", "-s", T.sid, "-b", id, key) end end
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
function T.new_block(flavor, known, columns, rows)
  local id = T.wait("a new " .. flavor, function()
    for _, block in ipairs(T.blocks(flavor)) do
      if not vim.tbl_contains(known, block) then return block end
    end
  end)
  T.resize(id, columns or 60, rows or 12)
  if flavor == "nvim.view" then T.wait("its window", function() return T.state(id).window end) end
  return id
end

function T.open(bundled)
  local result = T.json("do", "-s", T.sid, "-b", T.anchor, "open_project", "root=" .. T.root,
    "clean=" .. tostring(not bundled), "--json")
  result = result.result or result
  T.resize(result.tree, 40, 16)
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

function T.pid(id) return T.state(id).pid end
function T.alive(pid) return uv.kill(pid, 0) == 0 end

vim.fn.writefile({
  ('package.path = %q .. "/?.lua;" .. package.path'):format(vim.fs.dirname(here)),
  ('require("rex_nvim.setup") { nvim = %q, rex = %q }'):format(vim.v.progpath, rex),
}, dir .. "/rex.lua")
assert(uv.fs_symlink(vim.fs.dirname(here) .. "/rex_nvim", dir .. "/rex_nvim"))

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
if T.server then pcall(T.stop) end
-- The editors are detached on purpose, so stopping the server leaves them.
vim.system({ "pkill", "-f", dir .. "/state/rex.nvim/" }):wait(2000)
if not ok then
  io.stderr:write(err, "\n", (T.log or ""):sub(-3000), "\n")
  if vim.env.KEEP then io.stderr:write("Kept ", dir, "\n") os.exit(1) end
end
vim.fn.delete(dir, "rf")
os.exit(ok and 0 or 1)
