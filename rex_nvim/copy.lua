-- Run once per Finder drop. libuv copies the bytes directly and atomically
-- reserves each destination name, including when two drops race.
local destination = arg[1]
local result = {}

for i = 2, #arg do
  local source = arg[i]
  local name = vim.fs.basename(source)
  local path = vim.fs.joinpath(destination, name)
  local ok, err, code = vim.uv.fs_copyfile(source, path, { excl = true })
  if ok then
    result.first = result.first or path
  elseif not result.error then
    result.error = code == "EEXIST" and ("Exists: " .. name) or (err or "Copy failed")
  end
end

io.stdout:write(vim.json.encode(result))
