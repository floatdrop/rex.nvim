local T = ...
local uv = vim.uv
local a, b = T.root .. "/a.txt", T.root .. "/b.txt"
T.write(a, { "one", "two" })
T.write(b, { "bee" })
local edit, shows, ends, open = T.edit, T.shows, T.ends, T.open_with
local function read(path) return uv.fs_stat(path) and vim.fn.readfile(path)[1] end
local function first(view, text) T.wait(text, function() return vim.startswith(T.screen(view), text) end) end

local tab, pid = open()
edit(tab.view, a, "first ")
T.type(tab.view, "Isecond ")
T.key(tab.view, "escape")
T.ex(tab.view, "vsplit new.txt")
T.wait("the new file", function() return T.lua("return vim.fn.bufnr('new.txt')") ~= -1 end)
T.lua("vim.cmd('enew') vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'no name' })")
T.lua("vim.api.nvim_buf_set_lines(vim.fn.bufnr('new.txt'), 0, -1, false, { 'not on disk' })")
local finish = T.close_undoable(tab.window_id)
vim.wait(5500)
assert(T.alive(pid), "Neovim keeps running while the close can be undone")
finish()
ends(pid)
T.equal({ read(a), read(T.root .. "/new.txt") }, { "one" }, "Files on disk")
tab, pid = open()
T.equal(T.lua([[
  local found = {}
  for _, info in ipairs(vim.fn.getbufinfo({ bufmodified = 1 })) do
    found[vim.fs.basename(info.name)] = vim.api.nvim_buf_get_lines(info.bufnr, 0, 1, false)[1]
  end
  return found
]]), { ["a.txt"] = "second first one", ["new.txt"] = "not on disk", [""] = "no name" }, "Restored changes")
T.pass("unsaved text comes back with the project, also of new and unnamed files")

T.ex(tab.view, "buffer a.txt")
first(tab.view, "second first one")
T.type(tab.view, "u")
first(tab.view, "first one")
T.type(tab.view, "u")
first(tab.view, "one")
T.equal(T.state(tab.view).modified, false, "Modified after undoing everything")
T.key(tab.view, "ctrl+r", "ctrl+r")
first(tab.view, "second first one")
T.equal(vim.fn.glob(T.dir .. "/state/rex.nvim/*.unsaved*"), "", "Files left behind")
T.pass("with every step of its undo history")

T.ex(tab.view, "bwipeout! new.txt")
T.lua("for _, b in ipairs(vim.api.nvim_list_bufs()) do if vim.api.nvim_buf_get_name(b) == '' then vim.bo[b].modified = false end end")
edit(tab.view, b, "mine ")
T.cli("window", "close", "-s", T.sid, tab.window_id)
ends(pid)
vim.wait(1100) -- File times are in seconds.
T.write(b, { "changed elsewhere" })
tab, pid = open("buffer b.txt")
shows(tab.view, "mine bee")
T.equal(read(b), "changed elsewhere", "The file on disk")
assert(T.lua("return vim.fn.execute('messages')"):find("Changed on disk in the meantime: b.txt", 1, true))
T.pass("a file that something else changed is left alone, with a warning")

T.ex(tab.view, "edit! b.txt")
T.ex(tab.view, "vsplit a.txt")
T.wait("the split", function() return #T.blocks("nvim.view") == 2 end)
vim.wait(2500) -- Rex saves block state two seconds after a change.
T.stop()
ends(pid, "Neovim to quit without a server")
T.start()
local views = T.blocks("nvim.view")
for _, id in ipairs(views) do T.resize(id, 61, 12) end
local function pane(name) for _, id in ipairs(views) do if T.state(id).path == name then return id end end end
T.wait("both panes", function() return pane(a) and pane(b) end, 15000)
first(pane(a), "second first one")
T.focus(pane(a))
T.type(pane(a), "u")
first(pane(a), "first one")
T.pass("a server that stays away for long loses no text, undo history or panes")
