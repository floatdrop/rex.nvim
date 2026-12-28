local T = ...
local a = T.root .. "/a.txt"
T.write(a, { "one", "two" })
local edit, shows, ends, open = T.edit, T.shows, T.ends, T.open_with

local tab, pid = open("edit a.txt")
T.answer()
T.cli("window", "close", "-s", T.sid, tab.window_id)
ends(pid)
T.equal(T.question(), nil, "A question without unsaved changes")
T.pass("closing the tab ends Neovim")

tab, pid = open('echo "a\\nb\\nc"')
T.cli("window", "close", "-s", T.sid, tab.window_id)
ends(pid)
T.pass("also while Neovim waits for a key")

tab, pid = open()
edit(tab.view, a, "undone ")
local finish = T.close_undoable(tab.window_id)
local question = T.wait("the question", T.question)
T.equal(question.items[1].subtitle, "a.txt", "The files in question")
T.answer()
finish(true)
T.wait("the tab", function() return #T.blocks("nvim.view") == 1 end)
vim.wait(2500)
T.equal(T.pid(tab.view), pid, "The same Neovim after undo")
shows(tab.view, "undone one")
T.equal(T.question(), nil, "A second question")
T.pass("a tab with unsaved changes asks at once, and undo brings it back")

edit(tab.view, a, "kept ")
T.answer("reopen")
local asked = T.app(T.anchor)
T.focus(T.anchor)
finish = T.close_undoable(tab.window_id)
local view = T.new_block("nvim.view", { tab.view }, 60, 12)
T.equal(asked()[1].action, "session.undo_close", "The app can undo with all panes in place")
T.equal(T.pid(view), pid, "The same Neovim")
shows(view, "kept undone one")
T.answer()
finish()
vim.wait(2500)
assert(T.alive(pid), "The old tab does not end the reopened project")
T.pass("Reopen brings the project back")

local window
for _, block in ipairs(T.json("api", "call", "-s", T.sid, "session.list_blocks").blocks) do
  if block.block_id == view then window = block.window_id end
end
finish = T.close_undoable(window)
T.wait("the question", T.question)
tab = T.open()
T.equal(T.pid(tab.view), pid, "The same Neovim")
shows(tab.view, "kept undone one")
finish()
vim.wait(2500)
assert(T.alive(pid), "The old tab does not end the project")
T.pass("opening the project again before that continues where it was")

T.cli("api", "call", "session.destroy", vim.json.encode({ session_id = T.sid }))
ends(pid)
T.session()
tab, pid = open("buffer a.txt")
shows(tab.view, "kept undone one")
T.pass("closing the session ends Neovim too, and keeps unsaved text")
