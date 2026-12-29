-- Leaving a review without q. Downloads the bundled plugins, so it needs a
-- network connection.
local T = ...
T.write(T.root .. "/a.lua", { "return 1" })
T.git("init", "-q", "-b", "main")
T.git("add", "-A")
T.git("commit", "-qm", "Start")
T.write(T.root .. "/a.lua", { "return 2" })
local agent = T.shell(T.root, "/bin/cat")

local function open()
  assert(T.review(agent))
  local _, new = T.review_panes({})
  T.shows(new, "return 2")
  T.focus(new)
  T.wait("the focus", function() return T.state(new).active end)
  vim.wait(400)
  return new, T.pid(new)
end

local new, pid = open()
T.comment(new, "Why two?")
T.ex(new, "qa")
T.ends(pid, "the review to end")
T.shows(agent, "Why two?")
T.equal(T.focused(), agent, "The focused pane")
T.pass(":qa sends the comments to the agent and goes back to it")

new, pid = open()
assert(not T.screen(new):find("Why two?", 1, true), "Comments that were sent must not come again")
T.ex(new, "qa")
T.ends(pid, "the review to end")
T.shows(agent, "have no comments")
T.pass(":qa without comments says so, and the ones before are gone")
