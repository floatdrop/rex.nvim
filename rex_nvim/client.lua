-- Executed by the embedded editor after the user's init.lua. Channel 1 is
-- the UI which launched us with --embed. All file names arrive as data.
local api = vim.api
local windows, external = {}, {}
local main, active
local previous = {}

local function notify(event, ...)
  vim.rpcnotify(1, "rex." .. event, ...)
end

local function current_view()
  local win = api.nvim_get_current_win()
  if external[win] then return external[win] end
  if api.nvim_win_get_config(win).relative == "" and main then
    windows[main] = win
    return main
  end
  return active
end

local function publish()
  active = current_view()
  for id, win in pairs(windows) do
    if api.nvim_win_is_valid(win) then
      local buf = api.nvim_win_get_buf(win)
      local state = {
        pid = vim.fn.getpid(), window = win, buffer = buf, primary = id == main,
        path = api.nvim_buf_get_name(buf), cursor = api.nvim_win_get_cursor(win),
        modified = vim.bo[buf].modified, active = active == id,
        filetype = vim.bo[buf].filetype, buftype = vim.bo[buf].buftype,
        colorscheme = vim.g.colors_name or "", lazyvim = _G.LazyVim ~= nil,
        mode = api.nvim_get_mode().mode,
      }
      if not vim.deep_equal(state, previous[id]) then
        previous[id] = state
        notify("state", id, state)
      end
    end
  end
end

local queued = false
local function changed()
  if queued then return end
  queued = true
  vim.schedule(function()
    queued = false
    publish()
  end)
end

local function forget(id)
  if windows[id] then external[windows[id]] = nil end
  windows[id], previous[id] = nil, nil
  if main == id then main = nil end
  if active == id then active = nil end
end

local function focus(id)
  local win = windows[id]
  if not win or not api.nvim_win_is_valid(win) then return end
  -- A floating UI (e.g. a picker) belongs to its originating view.
  if current_view() ~= id then api.nvim_set_current_win(win) end
  active = id
end

local function edit(id, path)
  local win = windows[id]
  if api.nvim_get_current_win() ~= win then api.nvim_set_current_win(win) end
  local buf = vim.fn.bufadd(path)
  if api.nvim_buf_is_loaded(buf) then
    vim.bo[buf].buflisted = true
    api.nvim_win_set_buf(win, buf)
    return
  end
  api.nvim_cmd({
    cmd = "edit", args = { path }, magic = { file = false, bar = false },
    mods = { hide = true },
  }, {})
end

local function attach(req)
  if req.primary then
    main = req.id
    local win = api.nvim_get_current_win()
    for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
      local config = api.nvim_win_get_config(candidate)
      if config.relative == "" and not config.external then
        win = candidate
        if win == api.nvim_get_current_win() then break end
      end
    end
    windows[main] = win
    if req.path then edit(main, req.path) end
  else
    local buf = req.buffer or vim.fn.bufadd(req.path)
    vim.fn.bufload(buf)
    vim.bo[buf].buflisted = true
    local win = api.nvim_open_win(buf, true, { external = true, width = req.width, height = req.height })
    windows[req.id], external[win] = win, req.id
  end
  active = req.id
end

function _G.rex_nvim_request(req)
  local id = req.id
  local win = windows[id]
  if req.attach then
    attach(req)
  elseif req.error then
    vim.notify(req.error, vim.log.levels.ERROR, { title = "rex.nvim" })
  elseif not win then
    return
  elseif req.close then
    forget(id)
    if not req.primary and api.nvim_win_is_valid(win) then api.nvim_win_hide(win) end
  elseif req.width then
    if id ~= main then
      api.nvim_win_set_config(win, { width = req.width, height = req.height })
    end
  elseif req.path then
    if id == main and req.target and api.nvim_win_is_valid(req.target) then windows[id] = req.target end
    edit(id, req.path)
  else
    focus(id)
  end
  changed()
end

-- Keep the user's :split, picker and plugin windows inside the main grid.
-- These explicit commands create Rex panes and can also show unnamed buffers.
local function request_layout(kind, path)
  local id = current_view()
  if not id then return end
  local spec = { kind = kind }
  if path and path ~= "" then
    spec.path = vim.fn.fnamemodify(path, ":p")
  else
    spec.path = api.nvim_buf_get_name(0)
    if spec.path == "" then spec.buffer = api.nvim_get_current_buf() end
  end
  notify("layout", id, spec)
end

for name, kind in pairs({ RexSplit = "below", RexVsplit = "right", RexTab = "tab" }) do
  api.nvim_create_user_command(name, function(opts)
    request_layout(kind, opts.fargs[1])
  end, { nargs = "?", complete = "file" })
end
api.nvim_create_user_command("RexTree", function() request_layout("tree") end, {})

local group = api.nvim_create_augroup("RexNvim", { clear = true })
api.nvim_create_autocmd({
  "BufEnter", "BufFilePost", "BufModifiedSet", "BufWinEnter", "ColorScheme",
  "CursorMoved", "CursorMovedI", "FileType", "ModeChanged", "TabEnter", "WinEnter",
}, { group = group, callback = changed })
api.nvim_create_autocmd("WinClosed", {
  group = group,
  callback = function(ev)
    local id = external[tonumber(ev.match)]
    if id then
      forget(id)
      notify("close", id)
    end
    changed()
  end,
})
api.nvim_create_autocmd("VimEnter", {
  group = group, once = true, callback = function()
    vim.schedule(function() notify("ready") end)
  end,
})
