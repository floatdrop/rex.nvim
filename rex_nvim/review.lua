-- Runs inside the Neovim of a review, which exists only for that review.
-- review.nvim draws on a tab page and closes it at the end. Neovim keeps every
-- pane on the current tab page, so in the project's Neovim that would close the
-- project's panes too.
local api, fn = vim.api, vim.fn

return function(client)
  local M = {}
  local what = client.what -- base, target, and from: the pane that asked, with its agent if there is one

  --- Someone asked for the review again. The comments go to them now.
  function M.asked(again) what.from = again.from end

  --- What to call a buffer in titles and status lines.
  function M.label(buf)
    if vim.bo[buf].filetype == "codediff-explorer" then return "Changed files" end
    local revision, path = api.nvim_buf_get_name(buf):match("^codediff://.*///([^/]+)/(.+)$")
    if path then return path .. " at " .. revision:sub(1, 8) end
  end

  local function warn(text) vim.notify(text, vim.log.levels.WARN, { title = "Review" }) end

  local function unsaved()
    for _, info in ipairs(fn.getbufinfo({ bufmodified = 1, bufloaded = 1 })) do
      if info.name ~= "" and vim.bo[info.bufnr].buftype == "" then return true end
    end
  end

  -- Goes back to the pane that asked. Returns false if its agent is gone.
  local function answer(text)
    local result = client.action("review_done", {
      pane = what.from.pane, pid = what.from.pid, text = what.from.pid and text or nil,
    }):wait(10000)
    local ok, reply = pcall(vim.json.decode, result.stdout or "")
    return result.code == 0 and ok and (reply.result or reply).sent
  end

  -- The comments for the agent, or nil if there are none.
  local function written()
    local store = require("review.store")
    store.load(true)
    local comments = store.get_all()
    return #comments > 0 and require("review.export").generate_markdown(comments) or nil
  end

  local none = "I reviewed your changes and have no comments."
  local finished = false

  -- "q" in review.nvim. It copies the comments, archives them and closes.
  local function finish(close)
    if unsaved() then return warn("Save your changes first") end
    local export = require("review.config").get().export
    local text = written()
    if what.from then
      local sent = answer(text or none)
      if what.from.pid and not sent and text then
        what.from = nil
        fn.setreg("+", text)
        return warn("The agent is gone. Your comments are on the clipboard. Press q again to close.")
      end
      if sent then export.clipboard = false end
    end
    finished = true
    close()
    vim.cmd("qall!")
  end

  --- ":qa" and other ways to quit Neovim end the review as "q" does. If its tab
  --- was closed or Rex stopped, the comments stay for the next review instead.
  function M.quit()
    if finished or client.left() or vim.v.dying ~= 0 or not (what.from and what.from.pid) then return end
    if answer(written() or none) then require("review.store").archive_and_clear() end
  end

  local function open_in_project()
    local name = api.nvim_buf_get_name(0)
    local path = name:match("^codediff://.*///[^/]+/(.+)$")
    client.action("open_project", { path = path and vim.uv.cwd() .. "/" .. path or name })
  end

  -- codediff.nvim reads the changes in the background and then adds its list.
  local function when_open(origin, ready)
    local lifecycle, waited = require("codediff.ui.lifecycle"), 0
    local timer = assert(vim.uv.new_timer())
    timer:start(30, 30, vim.schedule_wrap(function()
      if timer:is_closing() then return end
      local tab, list = api.nvim_get_current_tabpage(), nil
      local wins = {}
      for _, win in ipairs(tab ~= origin and lifecycle.get_session(tab) and api.nvim_tabpage_list_wins(tab) or {}) do
        local config = api.nvim_win_get_config(win)
        if config.relative == "" and not config.external then wins[#wins + 1] = win end
        list = list or vim.bo[api.nvim_win_get_buf(win)].filetype == "codediff-explorer"
      end
      waited = waited + 30
      if waited > 60000 then warn("The changes did not load. See :messages") end
      if not list and waited <= 60000 then return end
      timer:close()
      if not list then return end
      table.sort(wins, function(a, b) return fn.win_screenpos(a)[2] < fn.win_screenpos(b)[2] end)
      ready(tab, wins)
    end))
  end

  -- With one pane per file, removed lines are drawn above the next one. Neovim
  -- leaves them out above the first line of a file unless it is told to scroll up:
  -- https://github.com/esmuellert/codediff.nvim/issues/521
  local function show_top(win)
    if require("codediff.ui.lifecycle").get_layout(api.nvim_get_current_tabpage()) ~= "inline" then return end
    local removed = 0
    for _, mark in ipairs(api.nvim_buf_get_extmarks(api.nvim_win_get_buf(win), -1, 0, { 0, -1 }, { details = true })) do
      if mark[4].virt_lines_above then removed = removed + #mark[4].virt_lines end
    end
    api.nvim_win_call(win, function()
      if removed == 0 or fn.line("w0") > 1 then return end
      fn.winrestview({ topfill = math.min(removed, api.nvim_win_get_height(win) - 1) })
    end)
  end

  function M.start()
    local ok, review = pcall(require, "review")
    if not ok then return warn("review.nvim is missing. Close this tab and start the review again.") end
    review.setup(vim.g.rex_review or {})
    require("codediff.ui.view.actions.panes").open_in_prev_tab = open_in_project
    local shown
    api.nvim_create_autocmd("User", { pattern = "CodeDiffRender", callback = vim.schedule_wrap(function(ev)
      for _, win in ipairs(fn.win_findbuf(ev.data.modified_bufnr)) do show_top(win) end
      -- review.nvim sets its keys 100 ms after a file is chosen. Git can take
      -- longer to load it, and then the file would have none.
      local file = { ev.data.path, ev.data.original_bufnr, ev.data.modified_bufnr }
      if vim.deep_equal(file, shown) then return end
      shown = file
      api.nvim_exec_autocmds("User", { group = "review", pattern = "CodeDiffFileSelect", data = ev.data })
    end) })
    api.nvim_create_autocmd("CursorMoved", { callback = function() if fn.line(".") == 1 then show_top(0) end end })
    local close = review.close
    review.close = function() finish(close) end
    require("review.store").load(true)
    local origin = api.nvim_get_current_tabpage()
    local range = what.base and what.base .. "..." .. (what.target or "")
    vim.cmd({ cmd = "CodeDiff", args = { range } })
    when_open(origin, function(tab, wins)
      client.spread(wins, { 0.2, 0.5 }, function()
        -- What :Review does once codediff.nvim is there. It waits only briefly.
        vim.t[tab].review_active = true
        api.nvim_exec_autocmds("TabEnter", { group = "review" })
      end)
      for _, name in ipairs({ "open", "open_branch", "open_commits" }) do
        review[name] = function() warn("Finish this review first, with q") end
      end
      api.nvim_create_autocmd("TabClosed", { callback = function() vim.schedule(function() vim.cmd("qall!") end) end })
    end)
  end

  return M
end
