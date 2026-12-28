-- Rex 1.1 preview supports drops on blocks of executable plugins. Its Lua helper
-- already dispatches the method but cannot declare that flavor field.
-- Only the helper's initial descriptor needs adapting. The helper owns the
-- server connection, terminal streams and all subsequent plugin messages.
local uv = vim.uv
local dir = vim.fn.fnamemodify(arg[0], ":p:h")
local read_fd, write_fd = assert(vim.env.REX_PLUGIN_PIPES):match("^(%d+),(%d+)$")
local out = assert(uv.new_pipe(false))
assert(out:open(tonumber(write_fd)))
local from_helper = assert(uv.new_pipe(false))
-- Rex.app starts its server with a shorter PATH than an interactive shell.
-- The Current directory follows the selected server release channel.
local function executable()
  if arg[2] then return arg[2] end -- arg[1] is the version of these files
  local bin = vim.env.REX_BIN_DIR
  if bin and vim.fn.executable(bin .. "/rex") == 1 then return bin .. "/rex" end
  local path = vim.fn.exepath("rex")
  if path ~= "" then return path end
  local mac = uv.os_homedir() .. "/Library/Application Support/com.superlogical.rex/"
    .. "RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
  assert(vim.fn.executable(mac) == 1, "Pass the absolute rex executable path after host.lua")
  return mac
end
local rex = executable()
vim.env.REX_NVIM_BINARY, vim.env.REX_NVIM_REX = vim.v.progpath, rex
vim.env.REX_PLUGIN_PIPES = "0,1"

local function declare(line)
  local message = vim.json.decode(line)
  if message.type ~= "welcome" then return line .. "\n" end
  for _, creator in ipairs(message.creators) do
    for _, flavor in ipairs(creator.flavors) do
      if flavor.name == "tree" then
        flavor.drop = { "file", "directory" }
      elseif flavor.name == "view" then
        flavor.drop = { "file", "text/plain" }
      end
    end
  end
  return vim.json.encode(message) .. "\n"
end

local exit_code
local helper = assert(uv.spawn(rex, {
  args = { "__internal", "lua-plugin", "--root", vim.fs.dirname(dir),
    "--file", dir .. "/init.lua", "--endpoint", assert(vim.env.REX_SERVER) },
  stdio = { tonumber(read_fd), from_helper, 2 },
}, function(code) exit_code = code end))

local header = ""
from_helper:read_start(function(err, bytes)
  assert(not err, err)
  if not bytes then
    from_helper:close()
    return
  end
  if header then
    local pos = bytes:find("\n", 1, true)
    if not pos then
      header = header .. bytes
      return
    end
    bytes = declare(header .. bytes:sub(1, pos - 1)) .. bytes:sub(pos + 1)
    header = nil
  end
  out:write(bytes)
end)
local function stopped()
  return exit_code and from_helper:is_closing()
end
while not stopped() do vim.wait(1000, stopped, 100) end
helper:close()
out:close()
os.exit(exit_code)
