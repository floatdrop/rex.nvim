local T = ...
local a = T.root .. "/a.txt"
T.write(a, { "one", "two" })
local edit, shows, ends, open = T.edit, T.shows, T.ends, T.open_with

local tab, pid = open("edit a.txt")
T.cli("window", "close", "-s", T.sid, tab.window_id)
ends(pid)
T.pass("closing the tab ends Neovim")

tab, pid = open('echo "a\\nb\\nc"')
T.cli("window", "close", "-s", T.sid, tab.window_id)
ends(pid)
T.pass("also while Neovim waits for a key")

tab, pid = open()
T.lua([[vim.api.nvim_create_autocmd("User", { pattern = "Slow", callback = function() vim.wait(1000, function() end) end })
  vim.defer_fn(function() vim.cmd("doautocmd User Slow") end, 20) return true]])
T.cli("window", "close", "-s", T.sid, tab.window_id)
ends(pid)
T.pass("also while an autocommand runs, when Neovim does not notice")

tab, pid = open()
edit(tab.view, a, "undone ")
local finish = T.close_undoable(tab.window_id)
vim.wait(1000)
finish(true)
T.wait("the tab", function() return #T.blocks("nvim.view") == 1 end)
vim.wait(5500)
T.equal(T.pid(tab.view), pid, "The same Neovim after undo")
shows(tab.view, "undone one")
T.pass("undo brings a tab with unsaved changes back")

finish = T.close_undoable(tab.window_id)
tab = T.open()
T.equal(T.pid(tab.view), pid, "The same Neovim")
shows(tab.view, "undone one")
finish()
vim.wait(5500)
assert(T.alive(pid), "The old tab does not end the project")
T.pass("opening the project again before that continues where it was")

T.cli("api", "call", "session.destroy", vim.json.encode({ session_id = T.sid }))
ends(pid)
T.session()
tab, pid = open("buffer a.txt")
shows(tab.view, "undone one")
T.pass("closing the session ends Neovim too, and keeps unsaved text")
