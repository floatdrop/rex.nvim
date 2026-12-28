local T = ...
local uv = vim.uv
local a, b = T.root .. "/a.txt", T.root .. "/b.txt"
T.write(a, { "one", "two" })
T.write(b, { "bee" })
local edit, shows, ends, open = T.edit, T.shows, T.ends, T.open_with
local function read(path) return uv.fs_stat(path) and vim.fn.readfile(path)[1] end

local tab, pid = open()
edit(tab.view, a, "undone ")
T.ex(tab.view, "vsplit new.txt")
T.wait("the new file", function() return T.lua("return vim.fn.bufnr('new.txt')") ~= -1 end)
T.lua("vim.cmd('enew') vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'no name' })")
T.lua("vim.api.nvim_buf_set_lines(vim.fn.bufnr('new.txt'), 0, -1, false, { 'not on disk' })")
local finish = T.close_undoable(tab.window_id)
local question = T.wait("the question", T.question)
for _, name in ipairs({ "a.txt", "new.txt", "unnamed file" }) do
  assert(question.items[1].subtitle:find(name, 1, true), name .. " in " .. question.items[1].subtitle)
end
vim.wait(1500)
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
]]), { ["a.txt"] = "undone one", ["new.txt"] = "not on disk", [""] = "no name" }, "Restored changes")
T.ex(tab.view, "buffer a.txt")
T.type(tab.view, "u")
T.wait("undo to go back to the file on disk", function() return T.screen(tab.view):find("^one") end)
T.pass("without an answer, unsaved text comes back with the project")

T.ex(tab.view, "bwipeout! new.txt")
T.lua("for _, b in ipairs(vim.api.nvim_list_bufs()) do if vim.api.nvim_buf_get_name(b) == '' then vim.bo[b].modified = false end end")
edit(tab.view, a, "saved ")
edit(tab.view, b, "clobbered ")
vim.wait(1100) -- File times are in seconds.
T.write(b, { "changed elsewhere" })
T.answer("save")
finish = T.close_undoable(tab.window_id)
T.wait("the file", function() return read(a) == "saved one" end)
vim.wait(500)
T.equal(T.lua("return vim.api.nvim_get_mode().mode"), "n", "The mode, without a question whether to overwrite")
finish()
ends(pid)
T.equal(read(b), "changed elsewhere", "A file that something else changed")
T.answer()
tab, pid = open("buffer b.txt")
shows(tab.view, "clobbered bee")
T.pass("Save writes the files, except over changes from elsewhere")

T.answer("discard")
finish = T.close_undoable(tab.window_id)
ends(pid, "Neovim to quit at once")
finish()
T.answer()
tab, pid = open("edit b.txt")
shows(tab.view, "changed elsewhere")
T.equal(T.state(tab.view).modified, false, "Discarded changes")
T.pass("Discard drops them")
