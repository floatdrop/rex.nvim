-- Neovim without a working client.lua, as after an incompatible update of Neovim.
local T = ...
vim.uv.fs_unlink(T.dir .. "/rex_nvim")
assert(vim.system({ "cp", "-R", vim.fs.dirname(T.here), T.dir .. "/rex_nvim" }):wait().code == 0)
T.write(T.dir .. "/rex_nvim/rex_nvim/client.lua", { "error('no such event')" })
T.cli("config", "reload")
-- Refused while the plugin restarts.
local tab = vim.json.decode(T.wait("the project to open", function()
  local ok, out = T.try("do", "-s", T.sid, "-b", T.anchor, "open_project", "root=" .. T.root, "clean=true", "--json")
  return ok and out
end))
tab = tab.result or tab
T.resize(tab.view, 60, 16)
T.wait("the reason", function()
  local text = T.screen(tab.view):gsub("%s+", " ") -- the pane wraps it
  return text:find("Neovim did not start", 1, true) and text:find("no such event", 1, true)
end, 15000)
T.pass("the pane says why Neovim did not start")
