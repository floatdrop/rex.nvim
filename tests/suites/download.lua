-- The first start, with a server in place of GitHub that accepts connections
-- and then says nothing until the test hangs up.
local T = ...
local server, connections = assert(vim.uv.new_tcp()), {}
assert(server:bind("127.0.0.1", 0))
server:listen(64, function()
  local connection = vim.uv.new_tcp()
  server:accept(connection)
  connections[#connections + 1] = connection
end)
T.write(T.dir .. "/config/git/config", {
  ('[url "http://127.0.0.1:%d/"]'):format(server:getsockname().port), "\tinsteadOf = https://github.com/",
})

local tab = T.json("do", "-s", T.sid, "-b", T.anchor, "open_project", "root=" .. T.root, "clean=false", "--json")
tab = tab.result or tab
T.resize(tab.view, 60, 16)
T.shows(tab.view, "Downloading plugins, 0 done")
T.shows(tab.view, "snacks.nvim")

-- Git tries some requests again, so keep hanging up.
server:close()
T.wait("the reason", function()
  for _, connection in ipairs(connections) do if not connection:is_closing() then connection:close() end end
  return T.screen(tab.view):find("could not download its plugins", 1, true)
end, 20000)
T.shows(tab.view, "127.0.0.1")
T.shows(tab.view, ":qa and reopen the project")
T.wait("no tree after a failed download", function() return #T.blocks("nvim.tree") == 0 end)

-- The editor still works for editing.
T.key(tab.view, "x")
T.wait("the editor", function() return T.screen(tab.view):find("could not download", 1, true) == nil end)
T.write(T.root .. "/a.txt", { "plain text" })
T.ex(tab.view, "edit a.txt")
T.shows(tab.view, "plain text")
