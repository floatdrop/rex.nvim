-- Closing and naming the tab of a review. Downloads the bundled plugins, so it
-- needs a network connection.
local T = ...
local file = T.root .. "/a.lua"
T.write(file, { "return 1" })
T.git("init", "-q", "-b", "main")
T.git("add", "-A")
T.git("commit", "-qm", "Start")
T.write(file, { "return 2" })
local agent = T.shell(T.root, "/bin/cat")

local function open(...)
  local tab = assert(T.review(agent, ...))
  local _, _, new = T.review_panes({})
  T.shows(new, "return 2")
  T.focus(new)
  T.wait("the focus", function() return T.state(new).active end)
  vim.wait(400)
  return tab.window_id, new, T.pid(new)
end
local function label(window)
  for _, other in ipairs(T.json("api", "call", "-s", T.sid, "session.view").windows) do
    if other.window_id == window then return other.label end
  end
end
local function no_panes() return #T.blocks("nvim.view") == 0 end

local window, new, pid = open("title= Fix  the answer ")
T.equal(label(window), "Fix the answer", "The name of the tab")
assert(T.review(agent, "title=Second try"))
T.equal(label(window), "Second try", "The name after asking again")
assert(T.review(agent))
T.equal(label(window), "Second try", "The name after asking again without one")
T.pass("the agent names the tab")

T.comment(new, "Kept?")
T.answer()
T.close_undoable(window)
T.ends(pid, "the review to end with its tab")
T.wait("its panes to go", no_panes)
T.equal(T.question(), nil, "A question without unsaved changes")
T.equal(vim.trim(T.screen(agent)), "", "What the agent got")
T.pass("closing the tab ends Neovim at once and sends nothing")

local first = pid
window, new, pid = open()
assert(pid ~= first, "A new Neovim")
T.equal(label(window), "Review project", "The name without a title")
T.shows(new, "Kept?")
T.pass("the next review has all three panes and the comments")

local finish = T.close_undoable(window)
finish(true)
vim.wait(2500)
assert(T.alive(pid), "Undo keeps the review")
T.equal(#T.blocks("nvim.view"), 3, "Panes after undo")
T.pass("undoing that right away keeps the review")

T.type(new, "R")
vim.wait(300)
T.type(new, "Ax")
T.key(new, "esc")
T.wait("the edit", function() return T.state(new).modified end)
T.close_undoable(window)
T.equal(T.wait("the question", T.question).items[1].subtitle, "a.lua", "The file in question")
T.ends(pid, "the review to end")
T.equal(vim.fn.readfile(file), { "return 2" }, "The file")
T.answer("save")
window, new, pid = open()
T.shows(new, "return 2x")
T.close_undoable(window)
T.ends(pid, "the review to end")
T.equal(vim.fn.readfile(file), { "return 2x" }, "The saved file")
T.pass("edits are kept without an answer, and saved if that is the answer")

window, new, pid = open()
T.stop()
vim.wait(1500)
assert(T.alive(pid), "Stopping the server must not end a review")
T.start()
T.resize(new, 70, 20)
T.wait("the review after a server restart", function() return T.state(new).path == file end, 10000)
T.equal(T.pid(new), pid, "The Neovim after a server restart")
T.equal(#T.blocks("nvim.view"), 3, "Panes after a server restart")
T.pass("a review survives a server restart")
