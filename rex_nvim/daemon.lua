-- One detached Neovim per project, and one for a review of it. They are not
-- children of the plugin or the Rex server, so unsaved work, undo history and
-- language servers survive a restart of both. The kind is "project", "clean" (without a
-- configuration) or "review".
local uv = vim.uv
local dir = vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2)))
local daemon = {}

local function base_path(root, kind)
  local state = vim.env.XDG_STATE_HOME
  if not state or state == "" then state = uv.os_homedir() .. "/.local/state" end
  state = state .. "/rex.nvim"
  vim.fn.mkdir(state, "p", tonumber("700", 8))
  local extra = (kind == "clean" or kind == "review") and "\n" .. kind or ""
  return state .. "/" .. vim.fn.sha256(root .. extra):sub(1, 16)
end

function daemon.socket(root, kind) return base_path(root, kind) .. ".sock" end

local function try(path)
  local pipe, done, err = assert(uv.new_pipe(false)), false, nil
  pipe:connect(path, function(e) done, err = true, e end)
  vim.wait(2000, function() return done end, 2)
  if done and not err then return pipe end
  pipe:close()
end

-- The name of a person's own configuration, if they use that. A review needs
-- plugins in versions that work together, so it uses the bundled one.
local function own(kind)
  local name = vim.env.REX_NVIM_CONFIG
  return kind == "project" and name ~= "" and name or nil
end

local function environment(kind, review)
  local env = vim.fn.environ()
  -- Set by the nvim -l that runs this file, or private to the plugin.
  for _, name in ipairs({ "NVIM", "VIM", "VIMRUNTIME", "MYVIMRC", "NVIM_LOG_FILE", "REX_PLUGIN_PIPES" }) do
    env[name] = nil
  end
  env.NVIM_APPNAME = own(kind) or "rex.nvim"
  env.REX_NVIM_CONFIG = own(kind)
  env.REX_NVIM_CLIENT = dir .. "/client.lua"
  env.REX_NVIM_REVIEW = review
  local list = {}
  for name, value in pairs(env) do list[#list + 1] = name .. "=" .. value end
  return list
end

-- Without client.lua no pane would ever hear from this Neovim, so do not go on.
local load_client = [[lua local ok, err = xpcall(dofile, debug.traceback, vim.env.REX_NVIM_CLIENT)
  if not ok then io.stderr:write(err) os.exit(1) end]]

local function spawn(root, kind, review, sock, log)
  local args = {
    "--headless", "--listen", sock, "--cmd", "let g:rex_nvim = v:true",
    "--cmd", (load_client:gsub("%s*\n%s*", " ")),
  }
  if kind == "clean" then
    table.insert(args, "--clean")
  elseif not own(kind) then
    vim.list_extend(args, { "-u", dir .. "/config/init.lua" })
  end
  local out = assert(uv.fs_open(log, "w", tonumber("600", 8)))
  local state = {}
  local handle, err = uv.spawn(vim.v.progpath, {
    args = args, cwd = root, env = environment(kind, review), detached = true, stdio = { nil, out, out },
  }, function(code) state.exited = code end)
  uv.fs_close(out)
  if handle then handle:unref() else state.exited = err end
  return state
end

-- Two bridges can start at once after a server restart. Only the one holding
-- the lock may replace a dead socket.
local function locked(path, run)
  local deadline = uv.now() + 15000
  while not uv.fs_mkdir(path, tonumber("700", 8)) do
    local stat = uv.fs_stat(path)
    if uv.now() > deadline or stat and os.time() - stat.mtime.sec > 15 then uv.fs_rmdir(path) end
    vim.wait(30)
  end
  local ok, result, err = pcall(run)
  uv.fs_rmdir(path)
  if not ok then return nil, result end
  return result, err
end

--- Why Neovim is not there, from what it printed.
function daemon.failure(root, kind)
  local log = base_path(root, kind) .. ".log"
  return "Neovim did not start.\n" .. table.concat(uv.fs_stat(log) and vim.fn.readfile(log, "", 20) or {}, "\n")
end

--- id is the block of the editor, and review is what to review, as JSON. Each
--- review has its own Neovim, because one that Rex keeps for undo still runs.
function daemon.connect(root, kind, id, review)
  local path = base_path(root, kind)
  local log = path .. ".log"
  if kind == "review" then path = path .. "-" .. id:match("%x+$") end
  local sock = path .. ".sock"
  local pipe = try(sock)
  if pipe then return pipe end
  return locked(path .. ".lock", function()
    pipe = try(sock)
    if pipe then return pipe end
    uv.fs_unlink(sock)
    local state = spawn(root, kind, review, sock, log)
    local deadline = uv.now() + 10000
    while not state.exited and uv.now() < deadline do
      pipe = uv.fs_stat(sock) and try(sock)
      if pipe then return pipe end
      vim.wait(10)
    end
    return nil, daemon.failure(root, kind)
  end)
end

return daemon
