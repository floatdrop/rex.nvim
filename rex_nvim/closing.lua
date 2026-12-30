-- Runs inside Neovim. Ends it when its panes are gone, and keeps unsaved text.
--
-- A bridge goes away when its panes close, but also when Rex restarts the plugin
-- or the server stops. After a restart the next one comes within seconds. If none
-- does, put what is not saved in a file and quit. The next Neovim of the project
-- starts with that text and its undo history.
local api, fn, uv = vim.api, vim.fn, vim.uv
local grace = 5000
-- All reviews of a project share this file, so the next one restores the text.
local store_path = vim.v.servername:gsub("%.sock$", ""):gsub("%-%x+$", "") .. ".unsaved"
local undo_path = store_path .. ".undo"

return function(client)
  local M = {}
  local editors = {} -- by channel: rex, server, session, hidden
  local timer = assert(uv.new_timer())

  local function live(chan) return next(api.nvim_get_chan_info(chan)) ~= nil end
  local function visible()
    for chan, editor in pairs(editors) do
      if live(chan) and not editor.hidden then return true end
    end
    return false
  end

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

  local function write(path, data)
    local file, err = uv.fs_open(path .. ".new", "w", tonumber("600", 8))
    if not file then return false, err end
    local written = uv.fs_write(file, data)
    local synced = uv.fs_fsync(file)
    uv.fs_close(file)
    return written == #data and synced and uv.fs_rename(path .. ".new", path)
  end

  local function read(path)
    local file = io.open(path, "rb")
    local data = file and file:read("*a")
    if file then file:close() end
    return data
  end

  local function label(path) return path ~= "" and fn.fnamemodify(path, ":t") or "an unnamed file" end

  --- The names of the files that are not saved.
  function M.unsaved()
    return table.concat(vim.tbl_map(function(info) return label(info.name) end, unsaved()), ", ")
  end

  -- "wundo" or "rundo". The undo history only fits the text it was written with.
  local function undo(buf, command)
    api.nvim_buf_call(buf, function() pcall(vim.cmd, "silent " .. command .. " " .. fn.fnameescape(undo_path)) end)
  end

  local function store()
    local entries = {}
    for _, info in ipairs(unsaved()) do
      undo(info.bufnr, "wundo!")
      entries[#entries + 1] = {
        path = info.name, lines = api.nvim_buf_get_lines(info.bufnr, 0, -1, false), line = info.lnum,
        filetype = vim.bo[info.bufnr].filetype, changed = fn.getftime(info.name), undo = read(undo_path),
      }
      uv.fs_unlink(undo_path)
    end
    return #entries == 0 or write(store_path, vim.mpack.encode(entries))
  end

  function M.restore()
    local ok, entries = pcall(vim.mpack.decode, read(store_path) or "")
    if not ok or type(entries) ~= "table" then return end
    local names, conflicts = {}, {}
    for _, entry in ipairs(entries) do
      local buf
      if entry.path ~= "" then
        buf = client.edit(entry.path)
        if fn.getftime(entry.path) ~= entry.changed then conflicts[#conflicts + 1] = label(entry.path) end
      else
        buf = api.nvim_create_buf(true, false)
        vim.bo[buf].filetype = entry.filetype
      end
      api.nvim_buf_set_lines(buf, 0, -1, false, entry.lines)
      if entry.undo and write(undo_path, entry.undo) then
        undo(buf, "rundo")
        uv.fs_unlink(undo_path)
      end
      api.nvim_buf_set_mark(buf, '"', math.min(math.max(entry.line, 1), #entry.lines), 0, {})
      names[#names + 1] = label(entry.path)
      -- From here on the swap file protects the text.
      api.nvim_buf_call(buf, function() pcall(vim.cmd, "silent preserve") end)
    end
    uv.fs_unlink(store_path)
    vim.schedule(function()
      vim.notify("Restored unsaved changes in " .. table.concat(names, ", "))
      if #conflicts > 0 then
        vim.notify("Changed on disk in the meantime: " .. table.concat(conflicts, ", "), vim.log.levels.WARN)
      end
    end)
  end

  local function quit()
    if visible() then return end
    if store() then
      M.left = true -- nobody asked Neovim to quit, see review.lua
      return vim.cmd("qall!")
    end
    vim.notify("Neovim keeps running: could not store unsaved changes in " .. store_path, vim.log.levels.ERROR)
  end

  local function leave()
    timer:start(grace, 0, function()
      -- A question that Neovim asks would hold back everything scheduled.
      local mode = api.nvim_get_mode()
      if not mode.blocking and not mode.mode:find("^r") then return vim.schedule(quit) end
      api.nvim_input("<C-c>")
      -- Only now does Neovim notice that the bridge is gone, see visible.
      timer:start(200, 0, vim.schedule_wrap(quit))
    end)
  end

  --- Run one of our actions in Rex, for the session and optionally a pane.
  function M.action(name, args, pane, done)
    local _, editor = next(editors)
    for chan, other in pairs(editors) do if live(chan) and not other.hidden then editor = other end end
    local command = { editor.rex, "-S", editor.server, "--autostart=false", "--timeout", "20s", "do", "-s", editor.session }
    if pane then vim.list_extend(command, { "-b", pane }) end
    vim.list_extend(command, { name, "--json", "--args", "-" })
    return vim.system(command, { text = true, stdin = vim.json.encode(args) }, done)
  end

  --- A bridge connected. Returns the channels of closed panes that it replaces.
  function M.connected(chan, info)
    timer:stop()
    local replaced = {}
    for other, editor in pairs(editors) do
      if not live(other) or editor.hidden and editor.session == info.session then
        replaced[#replaced + 1], editors[other] = other, nil
      end
    end
    editors[chan] = info
    return replaced
  end

  --- Rex keeps the panes of a closed tab for undo, and their bridge with them.
  function M.hidden(chan, hidden)
    if editors[chan] then editors[chan].hidden = hidden end
    -- For a review that is not worth a Neovim that keeps running. The comments are
    -- on disk, and the next one shows them. Wait in case the tab only moves.
    if client.review and hidden then vim.defer_fn(quit, 1000) end
  end

  api.nvim_create_autocmd("UILeave", { callback = function()
    if #api.nvim_list_uis() <= 1 then leave() end -- The one that leaves is still listed.
  end })
  -- Neovim drops the event during another autocommand, and a bridge that went away
  -- while Neovim was starting had no UI, so look as well.
  local function look()
    if vim.v.vim_did_enter == 1 and #api.nvim_list_uis() == 0 and not visible() and not timer:is_active() then leave() end
    vim.defer_fn(look, 1000)
  end
  look()
  return M
end
