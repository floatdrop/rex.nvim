-- Runs inside Neovim. Ends it when its panes are gone for good.
--
-- A bridge also goes away when Rex restarts the plugin or the server stops, and
-- then the panes come back. So when the last bridge is gone, ask the server: a
-- pane that a person closed is not listed any more. No answer means wait.
--
-- Rex keeps closed panes for undo, and their bridge with them. The plugin tells
-- us that they are hidden, which is the time to ask about unsaved changes.
local api, fn, uv = vim.api, vim.fn, vim.uv
-- All reviews of a project share this file, so the next one restores the text.
local store_path = vim.v.servername:gsub("%.sock$", ""):gsub("%-%x+$", "") .. ".unsaved"

return function(client)
  local M = {}
  local editors = {}            -- by block ID: rex, server, session, chan, hidden, missing
  local gone, asked, job = false, false, nil
  local timer, wait, alone = assert(uv.new_timer()), nil, false

  local function live(chan) return chan and next(api.nvim_get_chan_info(chan)) ~= nil end

  local function unsaved()
    local found = {}
    for _, info in ipairs(fn.getbufinfo({ bufmodified = 1, bufloaded = 1 })) do
      local empty = info.linecount == 1 and api.nvim_buf_get_lines(info.bufnr, 0, 1, false)[1] == ""
      -- Plugins use unlisted buffers without a name, for example to type a search.
      local real = info.name ~= "" or info.listed == 1 and not empty
      if real and vim.bo[info.bufnr].buftype == "" then found[#found + 1] = info end
    end
    table.sort(found, function(a, b)
      if a.lastused ~= b.lastused then return a.lastused < b.lastused end
      return a.bufnr < b.bufnr
    end)
    return found
  end

  -- Text that was not saved, for the next time the project opens.
  local function store()
    local entries = {}
    for _, info in ipairs(unsaved()) do
      entries[#entries + 1] = {
        path = info.name, lines = api.nvim_buf_get_lines(info.bufnr, 0, -1, false), line = info.lnum,
        filetype = vim.bo[info.bufnr].filetype, changed = fn.getftime(info.name),
      }
    end
    local file, err = uv.fs_open(store_path .. ".new", "w", tonumber("600", 8))
    if not file then return false, err end
    local data = vim.mpack.encode(entries)
    local written = uv.fs_write(file, data)
    local synced = uv.fs_fsync(file)
    uv.fs_close(file)
    return written == #data and synced and uv.fs_rename(store_path .. ".new", store_path)
  end

  function M.restore()
    local file = io.open(store_path, "rb")
    if not file then return end
    local ok, entries = pcall(vim.mpack.decode, file:read("*a"))
    file:close()
    if not ok then return end
    local names, conflicts = {}, {}
    for _, entry in ipairs(entries) do
      local buf
      if entry.path ~= "" then
        buf = client.edit(entry.path)
        if fn.getftime(entry.path) ~= entry.changed then conflicts[#conflicts + 1] = fn.fnamemodify(entry.path, ":t") end
      else
        buf = api.nvim_create_buf(true, false)
        vim.bo[buf].filetype = entry.filetype
      end
      api.nvim_buf_set_lines(buf, 0, -1, false, entry.lines)
      api.nvim_buf_set_mark(buf, '"', math.min(math.max(entry.line, 1), #entry.lines), 0, {})
      names[#names + 1] = entry.path ~= "" and fn.fnamemodify(entry.path, ":t") or "an unnamed file"
      -- From here on the swap file protects the text.
      api.nvim_buf_call(buf, function() pcall(vim.cmd, "silent preserve") end)
    end
    uv.fs_unlink(store_path)
    if #names == 0 then return end
    vim.schedule(function()
      vim.notify("Restored unsaved changes in " .. table.concat(names, ", "))
      if #conflicts > 0 then
        vim.notify("Changed on disk in the meantime: " .. table.concat(conflicts, ", "), vim.log.levels.WARN)
      end
    end)
  end

  local function save()
    -- No one would see a question. What cannot be written is stored.
    local confirm = vim.o.confirm
    vim.o.confirm = false
    for _, info in ipairs(unsaved()) do
      -- review.nvim sets this on files that can be written.
      if client.review then vim.bo[info.bufnr].readonly = false end
      -- Writing a file that something else changed would ask, with no one there.
      local known = vim.b[info.bufnr].rex_file_time
      local now = fn.getftime(info.name)
      if info.name ~= "" and (now == -1 or now == known) then
        api.nvim_buf_call(info.bufnr, function() pcall(vim.cmd, "silent write") end)
      end
    end
    vim.o.confirm = confirm
  end

  local function quit()
    if #unsaved() > 0 and not store() then
      gone = false
      return vim.notify("Neovim keeps running: could not store unsaved changes in " .. store_path, vim.log.levels.ERROR)
    end
    vim.cmd("qall!")
  end

  local function visible()
    for _, editor in pairs(editors) do
      if live(editor.chan) and not editor.hidden then return true end
    end
    return false
  end

  -- The project is back, so the question makes no sense any more. Not at once:
  -- it may be back because of the answer, which is still being carried out.
  local function cancel()
    local current = job
    if not current then return end
    vim.defer_fn(function()
      if job == current and visible() then current:kill("sigterm") end
    end, 3000)
  end

  --- Run one of our actions in Rex, for the session and optionally a pane.
  function M.action(name, args, pane, done, timeout)
    local _, editor = next(editors)
    for _, other in pairs(editors) do if live(other.chan) and not other.hidden then editor = other end end
    local command = {
      editor.rex, "-S", editor.server, "--autostart=false", "--timeout", timeout or "20s", "do", "-s", editor.session,
    }
    if pane then vim.list_extend(command, { "-b", pane }) end
    vim.list_extend(command, { name, "--json", "--args", "-" })
    return vim.system(command, { text = true, stdin = vim.json.encode(args) }, done)
  end

  local function ask()
    if job or asked then return end
    local _, editor = next(editors)
    local names = vim.tbl_map(function(info)
      return info.name ~= "" and fn.fnamemodify(info.name, ":t") or "unnamed file"
    end, unsaved())
    asked = true
    job = M.action("unsaved_changes", {
      root = uv.cwd(), files = table.concat(names, ", "), clean = editor.clean, review = client.review,
    }, nil, vim.schedule_wrap(function(result)
      job = nil
      if visible() then return end
      local ok, answer = pcall(vim.json.decode, result.stdout)
      answer = ok and type(answer) == "table" and (answer.result or answer).answer
      if answer == "discard" then return vim.cmd("qall!") end
      if answer == "save" then save() end
      if answer == "reopen" then asked = false
      elseif gone then quit() end
    end), "11m")
  end

  local function closed()
    gone = true
    if job then return end
    if #unsaved() > 0 and not asked then return ask() end
    quit()
  end

  local check
  local function later(ms)
    timer:start(ms, 0, function()
      -- A question that Neovim asks would hold back everything scheduled.
      local mode = api.nvim_get_mode()
      if alone and (mode.blocking or mode.mode:find("^r")) then api.nvim_input("<C-c>") end
      vim.schedule(check)
    end)
  end

  function check()
    local waiting, present = 0, false
    for _, editor in pairs(editors) do
      if live(editor.chan) then return end
    end
    if gone or not next(editors) then return end
    for id, editor in pairs(editors) do
      waiting = waiting + 1
      vim.system({
        editor.rex, "-S", editor.server, "--autostart=false", "--timeout", "5s", "api", "call", "session.list_blocks",
        vim.json.encode({ session_id = editor.session }),
      }, { text = true }, vim.schedule_wrap(function(result)
        local missing = result.code == 0 and not result.stdout:find(id, 1, true)
          or result.code ~= 0 and result.stderr:find("session_not_found", 1, true) ~= nil
        editor.missing = missing and (editor.missing or 0) + 1 or 0
        present = present or editor.missing < 2
        waiting = waiting - 1
        if waiting > 0 then return end
        for _, other in pairs(editors) do
          if live(other.chan) then return end
        end
        if not present then return closed() end
        wait = missing and 700 or math.min((wait or 1000) * 2, 300000)
        later(wait)
      end))
    end
  end

  --- A bridge connected. info is nil if it is from an older version. Returns
  --- the channels of closed panes that this one replaces.
  function M.connected(chan, info)
    gone, asked, wait, alone = false, false, nil, false
    cancel()
    if not info then return {} end
    local replaced = {}
    for id, editor in pairs(editors) do
      if id ~= info.editor and (not live(editor.chan) or editor.hidden and editor.session == info.session) then
        replaced[#replaced + 1] = editor.chan
        editors[id] = nil
      end
    end
    info.chan = chan
    editors[info.editor] = info
    return replaced
  end

  function M.hidden(chan, hidden)
    for _, editor in pairs(editors) do
      if editor.chan == chan then editor.hidden = hidden end
    end
    if visible() then
      gone, asked = false, false
      cancel()
    elseif client.review then
      -- Undo is not worth a Neovim that keeps running. The comments are on disk,
      -- and the next review shows them. Wait in case the tab only moves.
      vim.defer_fn(function() if not visible() then closed() end end, 1000)
    elseif #unsaved() > 0 then
      ask()
    end
  end

  -- UILeave misses a bridge that went away before Neovim had finished starting.
  api.nvim_create_autocmd("UILeave", { callback = function()
    wait, alone = nil, #api.nvim_list_uis() <= 1 -- The one that leaves is still listed.
    later(500)
  end })
  api.nvim_create_autocmd("VimEnter", { once = true, callback = function() later(3000) end })
  api.nvim_create_autocmd({ "BufReadPost", "BufWritePost", "FileChangedShellPost" }, {
    callback = function(ev)
      -- After FileChangedShell, a modified buffer still has the old content.
      if ev.event == "FileChangedShellPost" and vim.bo[ev.buf].modified then return end
      vim.b[ev.buf].rex_file_time = fn.getftime(api.nvim_buf_get_name(ev.buf))
    end,
  })
  api.nvim_create_autocmd("FileChangedShell", {
    callback = function() vim.v.fcs_choice = visible() and "ask" or "" end,
  })
  return M
end
