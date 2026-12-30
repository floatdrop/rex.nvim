-- Runs inside the project's Neovim, before any configuration. It keeps one
-- external Neovim window per Rex pane and is available to configurations as
-- require("rex_nvim"). Bridges come and go; everything here survives them.
local api, fn = vim.api, vim.fn
local dir = vim.fs.dirname(vim.env.REX_NVIM_CLIENT)
local M = { shortcuts = {} }
package.loaded["rex_nvim"] = M

local views, by_win, bridges, layers = {}, {}, {}, {}
local pid = fn.getpid()
local base, active, announced
local token = 0

-- Set in the Neovim of a review, see review.lua. The project's Neovim may have
-- the same files open, so this one makes no swap files for them.
local review = vim.env.REX_NVIM_REVIEW and vim.json.decode(vim.env.REX_NVIM_REVIEW)
vim.env.REX_NVIM_REVIEW = nil
M.reviewing = review ~= nil
local own = vim.env.REX_NVIM_CONFIG ~= nil -- a person's own configuration
if review then vim.o.swapfile = false end

local function notify(chan, event, ...)
  if bridges[chan] and not pcall(vim.rpcnotify, chan, "rex." .. event, ...) then bridges[chan] = nil end
end

local function broadcast(event, ...)
  for chan in pairs(bridges) do notify(chan, event, ...) end
end

-- Text for the panes while there is no editor to show, and text to read before
-- using it. A bridge may connect later than this, so M.connect repeats them.
local progress, notice
function M.progress(text)
  progress = text
  broadcast("send", { progress = text })
end
function M.notice(text)
  notice = text
  broadcast("send", { notice = text })
end

local function tell(id, data)
  data.id = id
  if views[id] then notify(views[id].chan, "send", data) end
end

local function valid(win) return win and api.nvim_win_is_valid(win) end
local function floating(win) return api.nvim_win_get_config(win).relative ~= "" end
local function normal(win)
  local config = api.nvim_win_get_config(win)
  return config.relative == "" and not config.external
end

local function current_view()
  return by_win[api.nvim_get_current_win()] or active
end

-- Neovim needs one ordinary window. It stays empty and is never shown.
local function ensure_base()
  if valid(base) and normal(base) and api.nvim_win_get_tabpage(base) == api.nvim_get_current_tabpage() then
    return base
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if normal(win) then base = win end
  end
  return base
end

local function scratch()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  return buf
end

-- Colors ---------------------------------------------------------------------

-- Without termguicolors, colors are numbers in the theme of the Rex app.
local function hl(name, key)
  local value = api.nvim_get_hl(0, { name = name, link = false })[vim.o.termguicolors and key or "cterm" .. key]
  return value and vim.o.termguicolors and ("#%06x"):format(value) or value
end

local function theme()
  local fg, bg = hl("Normal", "fg") or vim.o.termguicolors and "#d0d0d0" or nil, hl("Normal", "bg")
  return {
    fg = fg, on_accent = bg or vim.o.termguicolors and "#000000" or 16,
    status = hl("StatusLine", "bg") or hl("CursorLine", "bg") or bg,
    dim = hl("Comment", "fg") or fg, accent = hl("Function", "fg") or fg, insert = hl("String", "fg") or fg,
    visual = hl("Statement", "fg") or fg, changed = hl("Changed", "fg") or fg,
    error = hl("DiagnosticError", "fg") or fg, warn = hl("DiagnosticWarn", "fg") or fg,
  }
end

local colors = theme()
local mode_names = {
  n = "NORMAL", i = "INSERT", v = "VISUAL", V = "V-LINE", ["\22"] = "V-BLOCK",
  c = "COMMAND", R = "REPLACE", s = "SELECT", S = "SELECT", t = "TERMINAL",
}

-- What to call a window that shows no file: the file in it at a review, or the
-- name of the plugin that it belongs to.
local plugin_names = { ["neo-tree"] = "Files", ["neo-tree-popup"] = "Files", aerial = "Outline", snacks_layout_box = "Explorer" }
local function label_of(buf)
  local type = vim.bo[buf].filetype
  local unnamed = vim.bo[buf].buftype == "nofile" and type ~= "" and api.nvim_buf_get_name(buf) == ""
  return review and review.label(buf) or plugin_names[type] or unnamed and type or nil
end

local function status(win, buf, is_active)
  local c, left, right = colors, {}, {}
  local mode = api.nvim_get_mode().mode:sub(1, 1)
  local accent = (mode == "i" or mode == "t") and c.insert or mode:match("[vVsS\22]") and c.visual or c.accent
  if is_active then left[1] = { " " .. (mode_names[mode] or mode) .. " ", c.on_accent, accent, true } end
  local name = api.nvim_buf_get_name(buf)
  local label = label_of(buf) or name == "" and "Untitled" or fn.fnamemodify(name, ":~:.")
  if vim.bo[buf].buftype == "quickfix" then label = vim.w[win].quickfix_title or "Quickfix" end
  local color = c.dim
  if is_active then color = c.fg end -- which can be nil, the theme's own
  left[#left + 1] = { " " .. label, color }
  if vim.bo[buf].modified then left[#left + 1] = { " ●", c.changed } end
  if not is_active then return { left = left, right = right, bg = c.status, insert = c.insert } end
  if vim.b[buf].gitsigns_head then left[#left + 1] = { "  " .. vim.b[buf].gitsigns_head, c.dim } end
  local count = vim.diagnostic.count(buf)
  if (count[1] or 0) > 0 then right[#right + 1] = { ("✗ %d  "):format(count[1]), c.error } end
  if (count[2] or 0) > 0 then right[#right + 1] = { ("▲ %d  "):format(count[2]), c.warn } end
  if vim.bo[buf].filetype ~= "" then right[#right + 1] = { vim.bo[buf].filetype .. "  ", c.dim } end
  local cursor = api.nvim_win_get_cursor(win)
  right[#right + 1] = { ("%d:%d "):format(cursor[1], cursor[2] + 1), c.fg }
  return { left = left, right = right, bg = c.status, insert = c.insert }
end

-- The icon for the title of a pane, if the configuration has a plugin with icons.
local function icon(buf)
  local icons, devicons = package.loaded["mini.icons"], package.loaded["nvim-web-devicons"]
  if not icons and devicons then
    local name = fn.fnamemodify(api.nvim_buf_get_name(buf), ":t")
    return devicons.get_icon(name) or devicons.get_icon_by_filetype(vim.bo[buf].filetype, { default = true })
  end
  if not (icons and icons.get) then return end
  local text, _, unknown = icons.get("file", api.nvim_buf_get_name(buf))
  if unknown then text = icons.get("filetype", vim.bo[buf].filetype) end
  return text
end

-- Publishing -----------------------------------------------------------------

-- The size of a window that shows a whole pane. The last row is the status line.
local function fit(view, width, height)
  view.width, view.height = width or view.width, height and math.max(1, height - 1) or view.height
  api.nvim_win_set_config(view.win, { width = view.width, height = view.height })
end

local changed, adopt_splits
local function publish()
  adopt_splits() -- of plugins that open them without an event
  -- No event tells that a "Press ENTER" prompt is over.
  if api.nvim_get_mode().mode:find("^r") then vim.defer_fn(changed, 100) end
  -- Status line plugins turn these on, but Rex shows its own instead.
  for _, name in ipairs({ "laststatus", "showtabline" }) do
    if vim.o[name] ~= 0 then vim.o[name] = 0 end
  end
  local win = api.nvim_get_current_win()
  active = by_win[win] or active
  if active and views[active] then views[active].used = vim.uv.now() end
  for id, view in pairs(views) do
    if valid(view.win) then
      -- codediff.nvim and aerial.nvim size windows themselves, but here the panes decide.
      local resized = view.width and not view.layer
        and (api.nvim_win_get_width(view.win) ~= view.width or api.nvim_win_get_height(view.win) ~= view.height)
      if (review or view.sidebar) and resized then fit(view) end
      local buf = api.nvim_win_get_buf(view.win)
      local state = {
        pid = pid, window = view.win, buffer = buf, path = api.nvim_buf_get_name(buf),
        cursor = api.nvim_win_get_cursor(view.win), modified = vim.bo[buf].modified,
        active = active == id, buftype = vim.bo[buf].buftype, filetype = vim.bo[buf].filetype,
        mode = api.nvim_get_mode().mode, layer = view.layer and true or nil,
        icon = not view.layer and icon(buf) or nil, label = label_of(buf),
        base = active == id and win ~= base and normal(win) or nil,
        status = not view.layer and status(view.win, buf, active == id) or nil,
      }
      if not vim.deep_equal(state, view.state) then
        view.state = state
        notify(view.chan, "state", id, state)
      end
    end
  end
  local file = views[active]
  local path = file and file.state and file.state.buftype == "" and file.state.path
  if path and path ~= "" then
    for _, tree in pairs(views) do
      if tree.sidebar == "tree" and tree.chan == file.chan and tree.followed ~= path and valid(tree.win) then
        tree.followed = path
        M.reveal_file(tree.win, path)
      end
    end
  end
  -- Neovim moved to another pane by itself, for example to a definition.
  if active ~= announced then
    if active then tell(active, { focus = true, after_close = announced ~= false and not views[announced] }) end
    announced = active
  end
end

local queued = false
function changed()
  if queued then return end
  queued = true
  vim.schedule(function()
    queued = false
    publish()
  end)
end

local function forget(id)
  local view = views[id]
  if not view then return end
  if by_win[view.win] == id then by_win[view.win] = nil end
  views[id] = nil
  -- Rex focuses some pane when a floating one closes. false: correct that.
  if view.layer and announced == id then announced = false end
  if view.layer then layers[view.layer] = nil end
  if active == id then active = nil end
end

-- Panes ----------------------------------------------------------------------

local function open_window(buf, width, height, behind)
  -- A new window copies options from the current one. Start from the base so
  -- that a pane does not inherit the look of a quickfix list or a diff.
  local from = ensure_base()
  if behind then -- a popup, which must not notice
    return api.nvim_win_call(from, function()
      return api.nvim_open_win(buf, false, {
        external = true, width = width, height = height, border = "none", style = "minimal", noautocmd = true,
      })
    end)
  end
  if from then vim.cmd("noautocmd call nvim_set_current_win(" .. from .. ")") end
  return api.nvim_open_win(buf, true, {
    external = true, width = width, height = math.max(1, height), border = "none",
  })
end

local function replaceable(buf)
  return api.nvim_buf_get_name(buf) == "" and vim.bo[buf].buftype == "" and not vim.bo[buf].modified
    and api.nvim_buf_line_count(buf) == 1 and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
end

local function edit(win, path, cursor)
  local buf, old = fn.bufadd(path), api.nvim_win_get_buf(win)
  vim.bo[buf].buflisted = true
  api.nvim_set_current_win(win)
  -- Unlike nvim_win_set_buf, :buffer lets SwapExists decide about swap files.
  -- Recovery reports success as an error, hence the "!".
  vim.cmd("silent! keepalt buffer " .. buf)
  if cursor then pcall(api.nvim_win_set_cursor, win, cursor) end
  if old ~= buf and api.nvim_buf_is_valid(old) and replaceable(old) and #fn.win_findbuf(old) == 0 then
    api.nvim_buf_delete(old, {})
  end
end

-- A pane without a file continues with the last one that is not on screen.
local function next_buffer()
  local buffers = fn.getbufinfo({ buflisted = 1 })
  table.sort(buffers, function(a, b)
    if a.lastused ~= b.lastused then return a.lastused > b.lastused end
    return a.bufnr > b.bufnr
  end)
  local shown = {}
  for _, view in pairs(views) do
    if bridges[view.chan] and valid(view.win) then shown[api.nvim_win_get_buf(view.win)] = true end
  end
  for _, info in ipairs(buffers) do
    local content = info.name ~= "" or info.changed == 1
    if content and not shown[info.bufnr] and vim.bo[info.bufnr].buftype == "" then return info.bufnr end
  end
  return api.nvim_create_buf(true, false)
end

-- The file pane that was used last, of those with a bridge or of those without.
local function latest(connected)
  local found
  for id, view in pairs(views) do
    if (bridges[view.chan] or false) == connected and not view.layer and not view.sidebar and valid(view.win) then
      if not found or (view.used or 0) > (views[found].used or 0) then found = id end
    end
  end
  return found
end

-- The window of a pane that closed with its tab, or while no bridge listened.
local function abandoned()
  local found = latest(false)
  if not found then return end
  local view = views[found]
  forget(found)
  return { win = view.win }
end

local attached -- called with the ID of every new pane
local function attach(req)
  local id, view = req.id, views[req.id]
  local same, previous = req.pid == pid, api.nvim_get_current_win()
  if view and valid(view.win) then
    view.chan, view.state = req.chan, nil
    fit(view, req.width, req.height)
  elseif req.sidebar then
    if not M.has(req.sidebar) then
      -- The plugins could not be installed. Leave the editor usable on its own.
      notify(req.chan, "close", id)
      return
    end
    view = { win = open_window(scratch(), req.width, req.height - 1), sidebar = req.sidebar }
    M.sidebars[req.sidebar](view.win, previous)
  elseif req.token then
    local layer = same and layers[req.token]
    if not layer then
      notify(req.chan, "close", id)
      return
    end
    view = { win = open_window(scratch(), req.width, req.height, layer.popup), layer = req.token }
  elseif same and valid(req.window) and not by_win[req.window] then
    view = { win = req.window }
    fit(view, req.width, req.height)
  else
    local buf = same and req.buffer and api.nvim_buf_is_valid(req.buffer) and req.buffer
    local path = not buf and not review and req.path ~= "" and req.path or nil
    view = not buf and not path and abandoned()
    if view then
      fit(view, req.width, req.height)
    else
      view = { win = open_window(buf or (path or review) and scratch() or next_buffer(), req.width, req.height - 1) }
    end
    if path then edit(view.win, path, req.cursor) end
  end
  view.chan = req.chan
  views[id], by_win[view.win] = view, id
  if not view.layer then view.width, view.height = req.width, math.max(1, req.height - 1) end
  if view.layer and layers[view.layer] and layers[view.layer].popup and floating(previous) then
    active, announced = id, id
    return
  end
  -- On launch and reconnect a sidebar can arrive after the file. If a person
  -- asked for it, Rex gives it the focus.
  if (view.sidebar or req.stay) and by_win[previous] and valid(previous) then
    api.nvim_set_current_win(previous)
    return
  end
  api.nvim_set_current_win(view.win)
  active, announced = id, id
  if attached then attached(id) end
end

local function close(id)
  local view = views[id]
  forget(id)
  if not view then return end
  local moved = vim.iter(pairs(layers)):any(function(_, layer) return layer.popup end)
  if view.layer and not moved then -- a popup that moves to a pane of its own stays
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      if valid(win) and floating(win) then pcall(api.nvim_win_close, win, true) end
    end
  end
  if valid(view.win) then pcall(api.nvim_win_hide, view.win) end
end

local spread_out = not review -- a review first shows its own windows, see spread

-- Convert an ordinary split into a Rex pane beside the pane it came from.
local function adopt(win)
  if not valid(win) or win == base or not normal(win) or by_win[win] then return end
  if fn.getcmdwintype() ~= "" or not next(bridges) then return end
  local id = active or next(views)
  if not id then return end
  local width, height = api.nvim_win_get_width(win), api.nvim_win_get_height(win)
  local column = fn.winlayout()[1] == "col"
  local share = column and height / vim.o.lines or width / vim.o.columns
  local before = fn.win_screenpos(win)[column and 1 or 2] < fn.win_screenpos(base)[column and 1 or 2]
  -- Its content can be in floating windows, as in the explorer of snacks.nvim.
  local current = api.nvim_get_current_win()
  local focus = current == win or api.nvim_win_get_config(current).win == win
  api.nvim_win_set_config(win, { external = true, width = width, height = height, border = "none" })
  tell(id, { layout = {
    kind = column and "below" or "right", window = win, pid = pid, before = before, stay = not focus,
    ratio = math.max(0.1, math.min(0.9, before and share or 1 - share)),
  } })
end

function adopt_splits()
  if not spread_out or #api.nvim_list_tabpages() > 1 and not review then return end
  ensure_base()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do adopt(win) end
end

-- A tabpage would carry every pane along and close them with it. Move its
-- window to a Rex tab instead.
local function adopt_tab()
  local win = api.nvim_get_current_win()
  if not normal(win) or #api.nvim_list_tabpages() == 1 then return end
  local buf, id = api.nvim_win_get_buf(win), active or next(views)
  base = win
  vim.cmd("silent! tabonly!")
  api.nvim_win_set_buf(base, scratch())
  if id then tell(id, { layout = { kind = "tab", buffer = buf, pid = pid } }) end
end

-- Show the windows of the current tab page as panes, from left to right. The
-- first one takes over the pane that is there. A share is the part that stays
-- on the left when the next pane is split off.
local function spread(wins, shares, done)
  local id, last = active, 1
  base = api.nvim_open_win(scratch(), false, { split = "below", win = -1, height = 1 })
  for _, win in ipairs(wins) do
    local width, height = api.nvim_win_get_width(win), api.nvim_win_get_height(win)
    api.nvim_win_set_config(win, { external = true, width = width, height = height, border = "none" })
  end
  -- After a crash, the panes of the review before it are still there.
  for other in pairs(views) do
    if other ~= id then
      close(other)
      broadcast("close", other)
    end
  end
  local view = views[id]
  local old = view.win
  by_win[old], by_win[wins[1]], view.win = nil, id, wins[1]
  fit(view)
  api.nvim_win_close(old, true)
  local function split(from)
    last = last + 1
    if not wins[last] then
      attached, spread_out = nil, true
      return done()
    end
    tell(from, { layout = { kind = "right", window = wins[last], pid = pid, ratio = shares[last - 1] } })
  end
  attached = function(new) if by_win[wins[last]] == new then vim.schedule(function() split(new) end) end end
  split(id)
  changed()
end

-- Rex surfaces ---------------------------------------------------------------

local function layout(spec)
  local id = current_view()
  if not id then return false end
  spec.pid = pid
  tell(id, { layout = spec })
  return true
end

--- Show a file, or the current buffer, in another pane.
---@param kind "right"|"below"|"tab"
function M.open(kind, path)
  local spec = { kind = kind }
  if path and path ~= "" then
    spec.path = fn.fnamemodify(path, ":p")
  else
    spec.buffer, spec.path = api.nvim_get_current_buf(), api.nvim_buf_get_name(0)
    spec.cursor = api.nvim_win_get_cursor(0)
  end
  return layout(spec)
end

--- Run a command in a Rex terminal, which outlives Neovim. No command: a shell.
---@param command? string[]
---@param opts? { kind?: "below"|"right"|"tab"|"layer", cwd?: string, label?: string, keep?: boolean }
function M.terminal(command, opts)
  opts = opts or {}
  return layout({
    kind = opts.kind or "below", ratio = 0.7, label = opts.label,
    terminal = { command = command, cwd = opts.cwd or fn.getcwd(), keep = opts.keep },
  })
end

--- Run code that opens floating windows, such as a picker, in a floating Rex
--- pane over the whole tab instead of inside the current pane.
---@param run fun(win: integer) gets the window that is current before that
---@param title? string
function M.layer(run, title)
  local view = views[current_view()]
  if view and view.layer then return run(api.nvim_get_current_win()) end
  token = token + 1
  if view and view.sidebar then
    -- A file that is chosen there belongs in a file pane, not in the sidebar.
    local name = "layer " .. token
    M.shortcuts[name] = function()
      M.shortcuts[name] = nil
      M.layer(run, title)
    end
    return M.project(name)
  end
  layers[token] = { run = run, origin = api.nvim_get_current_win() }
  if not layout({ kind = "layer", token = token, title = title or "Neovim" }) then
    layers[token] = nil
    run(api.nvim_get_current_win())
  end
end

-- Rex knows which split can display a file. Neovim also sees windows
-- belonging to other Rex tabs and sessions, and those kept for undo.
function M.tree_open(event)
  local id = by_win[event.state.winid]
  if not id then return end
  local kinds = { split = "below", vsplit = "right", tabnew = "tab" }
  tell(id, { project = { path = event.path, kind = kinds[event.open_cmd] } })
  return { handled = true }
end

function M.project(shortcut)
  local id = current_view()
  if id and views[id].sidebar then
    tell(id, { project = { shortcut = shortcut } })
  else
    M.shortcuts[shortcut]()
  end
end

local function sidebar(kind)
  if M.has(kind) then return layout({ kind = kind }) end
  return M.instead(kind)
end
function M.tree() return sidebar("tree") end
function M.outline() return sidebar("outline") end
function M.zoom() return layout({ kind = "zoom" }) end
---@param direction "left"|"right"|"up"|"down"
function M.navigate(direction) return layout({ kind = "navigate", direction = direction }) end

-- Popups that cover most of a pane move to a floating pane, see ui.lua.
local function placed(win)
  local config = api.nvim_win_get_config(win)
  local edge = type(config.border) == "table" and 2 or 0
  return { config.row, config.col, config.width + edge, config.height + edge, vim.o.columns, vim.o.lines, edge }
end

-- Its own title, or the program, plugin or file in it.
local function title_of(win)
  local buf, title = api.nvim_win_get_buf(win), ""
  for _, part in ipairs(api.nvim_win_get_config(win).title or {}) do title = title .. part[1] end
  title = vim.trim(title:gsub("%s+", " "))
  if title ~= "" then return title end
  local name, type = api.nvim_buf_get_name(buf), vim.bo[buf].filetype
  local program = name:match("^term://.*//%d+:([^%s;]+)")
  if not program and vim.bo[buf].buftype ~= "" and type ~= "" then return label_of(buf) or type end
  title = fn.fnamemodify(program or name, ":t")
  return title ~= "" and title or "Neovim"
end

function M.move_popup(id, bounds)
  local win = api.nvim_get_current_win()
  -- A comment in a review belongs next to the changes.
  if review or active ~= id or not floating(win) then return false end
  token = token + 1
  layers[token] = { origin = views[id].win, popup = win, placed = placed(win) }
  return layout({
    kind = "layer", token = token, title = title_of(win), bounds = bounds, share = { bounds.w, bounds.h },
  })
end

-- A single popup that ignores the new size of the screen keeps its share of it.
local function scale(layer)
  local win = layer.popup
  if not valid(win) or api.nvim_win_get_config(win).relative ~= "editor" then return end
  for _, other in ipairs(api.nvim_tabpage_list_wins(0)) do
    if other ~= win and floating(other) and vim.wo[other].winblend < 50 then return end
  end
  local before, now = layer.placed, placed(win)
  if vim.deep_equal({ unpack(before, 1, 4) }, { unpack(now, 1, 4) }) then
    local x, y = now[5] / before[5], now[6] / before[6]
    api.nvim_win_set_config(win, {
      relative = "editor", row = math.floor(now[1] * y), col = math.floor(now[2] * x),
      width = math.max(1, math.floor(now[3] * x) - now[7]), height = math.max(1, math.floor(now[4] * y) - now[7]),
    })
  end
  layer.placed = placed(win)
end

local function finish_layer(id)
  close(id)
  broadcast("close", id)
end

local relayout
local function start_layer(id)
  local view = views[id]
  local layer = view and layers[view.layer]
  if not layer then return end
  -- Rex reports a closed pane a moment late. Its popup must be gone by now, or
  -- closing it would take the new one along.
  for other, old in pairs(vim.deepcopy(views)) do
    if old.layer and other ~= id then finish_layer(other) end
  end
  -- The layer lasts as long as focus stays in the floats it opened. Pickers
  -- open late, or not at all when they find nothing. Some are gone again before
  -- the timer looks for them.
  local seen, waited = layer.popup ~= nil, 0
  local entered = api.nvim_create_autocmd("WinEnter", { callback = function()
    seen = seen or floating(api.nvim_get_current_win())
  end })
  local ok, err = pcall(layer.run or relayout, layer.origin)
  if not ok then vim.notify(tostring(err), vim.log.levels.ERROR) end
  local timer = assert(vim.uv.new_timer())
  timer:start(60, 60, vim.schedule_wrap(function()
    if timer:is_closing() then return end
    local float = floating(api.nvim_get_current_win())
    seen, waited = seen or float, waited + 60
    if views[id] and (float or not seen and waited < 3000 and ok) then return end
    timer:close()
    api.nvim_del_autocmd(entered)
    if not views[id] then return end
    if valid(layer.origin) and by_win[api.nvim_get_current_win()] == id then
      api.nvim_set_current_win(layer.origin)
    end
    finish_layer(id)
    changed()
  end))
end

-- Popups lay themselves out again on VimResized. Neovim skips that event while
-- another autocommand runs, so repeat it once the size of a layer has settled.
local settle = assert(vim.uv.new_timer())
function relayout()
  settle:start(80, 0, vim.schedule_wrap(function()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      if floating(win) then
        api.nvim_exec_autocmds("VimResized", { modeline = false })
        break
      end
    end
    local layer = views[active] and layers[views[active].layer]
    if layer and layer.popup then scale(layer) end
  end))
end

-- Clipboard ------------------------------------------------------------------

-- Rex copies to the clipboard of the computer showing the pane, which may not
-- be this one. It cannot read that clipboard, so pasting uses the local tool
-- if its content is newer than the last yank, and the yank otherwise.
local yank = { lines = { "" }, type = "v" }
local reader = fn.executable("pbpaste") == 1 and { "pbpaste" }
  or vim.env.WAYLAND_DISPLAY and fn.executable("wl-paste") == 1 and { "wl-paste", "--no-newline" }
  or vim.env.DISPLAY and fn.executable("xclip") == 1 and { "xclip", "-o", "-selection", "clipboard" }

local function copy(lines, type)
  local entry = { lines = lines, type = type }
  yank = entry
  if reader then
    vim.system(reader, { timeout = 1000 }, function(result) entry.before = result.stdout end)
  end
  local id = current_view()
  if id then tell(id, { copy = table.concat(lines, "\n") }) end
end

local function paste()
  if reader then
    local text = vim.system(reader, { timeout = 1000 }):wait().stdout or ""
    local newer = text ~= yank.before and (yank.before or yank.lines[1] == "" and #yank.lines == 1)
    if newer and text ~= "" and text ~= table.concat(yank.lines, "\n") then
      return { vim.split(text, "\n", { plain = true }), "" }
    end
  end
  return { yank.lines, yank.type }
end

vim.g.clipboard = {
  name = "Rex", copy = { ["+"] = copy, ["*"] = copy }, paste = { ["+"] = paste, ["*"] = paste },
}

-- Requests from the bridge ---------------------------------------------------

local closing = dofile(dir .. "/closing.lua") {
  review = M.reviewing,
  edit = function(path)
    edit(base, path)
    return api.nvim_win_get_buf(base)
  end,
}

M.unsaved = closing.unsaved

if review then
  review = dofile(dir .. "/review.lua") {
    what = review, spread = spread,
    action = function(name, args) return closing.action(name, args, active) end,
    left = function() return closing.left end,
  }
  attached = function()
    attached = nil
    vim.defer_fn(review.start, 200)
  end
end

--- Review what is not committed, in a tab of its own.
function M.review()
  closing.action("review", { path = vim.uv.cwd() }, active, vim.schedule_wrap(function(result)
    if result.code ~= 0 then vim.notify(vim.trim(result.stderr), vim.log.levels.WARN, { title = "Review" }) end
  end))
end

-- Windows whose Rex block closed while no bridge was listening.
local function prune()
  for id, view in pairs(views) do
    if not bridges[view.chan] then close(id) end
  end
end

function M.connect(chan, info)
  for other in pairs(bridges) do
    if not next(api.nvim_get_chan_info(other)) then bridges[other] = nil end
  end
  bridges[chan] = true
  for _, old in ipairs(closing.connected(chan, info)) do
    if bridges[old] then notify(old, "quit") end
    bridges[old] = nil
  end
  if notice then notify(chan, "send", { notice = notice }) end
  if vim.v.vim_did_enter == 0 then
    if progress then notify(chan, "send", { progress = progress }) end
    return false
  end
  vim.defer_fn(prune, 10000)
  return true
end

function M.request(chan, req)
  local id, view = req.id, views[req.id]
  if req.attach then
    req.chan = chan
    attach(req)
  elseif req.hidden ~= nil then
    closing.hidden(chan, req.hidden)
  elseif req.review then
    review.asked(vim.json.decode(req.review))
  elseif req.error then
    vim.notify(req.error, vim.log.levels.ERROR, { title = "rex.nvim" })
    if req.token and layers[req.token] then
      local run = layers[req.token].run
      layers[req.token] = nil
      if run then run(api.nvim_get_current_win()) end
    end
  elseif not view then
    return
  elseif req.close then
    -- This arrives a moment late, see start_layer.
    local layer = active == id and layers[view.layer]
    close(id)
    if layer and valid(layer.origin) then api.nvim_set_current_win(layer.origin) end
  elseif req.start then
    vim.schedule(function() start_layer(id) end)
  elseif req.width then
    if valid(view.win) then
      if view.layer then
        api.nvim_win_set_config(view.win, { width = req.width, height = math.max(1, req.height) })
        relayout()
      else
        fit(view, req.width, req.height)
      end
    end
  elseif req.path then
    edit(view.win, req.path)
    active, announced = id, id
  elseif req.shortcut and valid(view.win) and M.shortcuts[req.shortcut] then
    -- Execute the action, not the keystrokes: the file may still be in Insert mode.
    vim.cmd.stopinsert()
    api.nvim_set_current_win(view.win)
    active, announced = id, id
    M.shortcuts[req.shortcut]()
  elseif req.focus and valid(view.win) then
    -- A popup must not show up in this pane before start_layer notices.
    local top = active ~= id and views[active] and layers[views[active].layer]
    if top and top.popup then finish_layer(active) end
    -- A floating window, such as a picker, belongs to the pane it opened in.
    if view.sidebar and active ~= id then vim.cmd.stopinsert() end
    if not (active == id and floating(api.nvim_get_current_win())) then api.nvim_set_current_win(view.win) end
    active, announced = id, id
  end
  changed()
  return active
end

-- The bridge calls this after it dismissed a question, see ui.lua.
function M.unanswered()
  M.notice("Something asked a question while Neovim started, and got no answer, because no pane could show it yet.\n\n"
    .. "If anything is missing, start this configuration once in plain Neovim.\n\nPress any key to go on.")
end

-- The bridge calls this when a message has been on the status row for a while.
function M.clear_message()
  if api.nvim_get_mode().mode:match("^[niv]") then api.nvim_echo({ { "" } }, false, {}) end
end

for name, kind in pairs({ RexSplit = "below", RexVsplit = "right", RexTab = "tab" }) do
  api.nvim_create_user_command(name, function(opts) M.open(kind, opts.fargs[1]) end,
    { nargs = "?", complete = "file", desc = "Open in a Rex pane" })
end
api.nvim_create_user_command("RexTree", M.tree, { desc = "Focus the project tree" })
api.nvim_create_user_command("RexOutline", M.outline, { desc = "Focus the outline of the file" })
api.nvim_create_user_command("RexReview", M.review, { desc = "Review what is not committed" })
api.nvim_create_user_command("RexTerminal", function(opts)
  local command = opts.args ~= "" and { vim.o.shell, "-c", opts.args } or nil
  M.terminal(command, { label = opts.args ~= "" and opts.args or nil, keep = true })
end, { nargs = "*", complete = "shellcmd", desc = "Run a command in a Rex terminal" })

assert(loadfile(dir .. "/plugins.lua"))(M)

-- Events ---------------------------------------------------------------------

local group = api.nvim_create_augroup("RexNvim", { clear = true })
local function on(event, callback, opts)
  api.nvim_create_autocmd(event, vim.tbl_extend("force", { group = group, callback = callback }, opts or {}))
end

on({
  "BufEnter", "BufFilePost", "BufWinEnter", "BufWritePost", "CursorMoved", "CursorMovedI",
  "DiagnosticChanged", "FileType", "ModeChanged", "WinEnter",
}, function() changed() end)
-- Neovim 0.13 replaced BufModifiedSet.
if fn.exists("##BufModifiedSet") == 1 then on("BufModifiedSet", function() changed() end)
else on("OptionSet", function() changed() end, { pattern = "modified" }) end
on("User", function() changed() end, { pattern = "GitSignsUpdate" })
local function recolor()
  colors = theme()
  changed()
end
on("ColorScheme", recolor)
on("OptionSet", recolor, { pattern = "termguicolors" })
on("WinNew", function() vim.schedule(adopt_splits) end)
if not review then on("TabNewEntered", function() vim.schedule(adopt_tab) end) end
on("WinEnter", function()
  if api.nvim_get_current_win() ~= base then return end
  -- Closing a pane can land in the hidden window. Continue in a visible one.
  vim.schedule(function()
    if api.nvim_get_current_win() ~= base then return end
    local id = active and views[active] and active or latest(true) or next(views)
    if id and valid(views[id].win) then api.nvim_set_current_win(views[id].win) end
  end)
end)
on("WinClosed", function(ev)
  local id = by_win[tonumber(ev.match)]
  if id then
    local chan = views[id].chan
    forget(id)
    notify(chan, "close", id)
  end
  changed()
end)

-- Crash recovery -------------------------------------------------------------

-- A process that was just killed counts as running until it is reaped.
local function swap_info(swap)
  local info = fn.swapinfo(swap)
  for _ = 1, 10 do
    if (info.pid or 0) == 0 then break end
    vim.uv.sleep(50)
    info = fn.swapinfo(swap)
  end
  return info
end

-- Decide without asking: the question would block an editor no pane shows yet.
on("SwapExists", function(ev)
  local swap, name = vim.v.swapname, fn.fnamemodify(ev.file, ":t")
  local info = swap_info(swap)
  if (info.pid or 0) ~= 0 then
    vim.v.swapchoice = "o"
    vim.schedule(function()
      vim.notify(name .. " is read-only: another Neovim has it open", vim.log.levels.WARN)
    end)
  elseif info.dirty == 1 then
    vim.v.swapchoice = "r"
    vim.schedule(function()
      fn.delete(swap)
      vim.notify("Recovered unsaved changes in " .. name)
    end)
  else
    vim.v.swapchoice = "d"
  end
end)

-- After a crash or a reboot, bring back every unsaved file of this project,
-- including those that were not in a pane.
local function recover()
  local folder = vim.opt.directory:get()[1]:gsub("/+$", "")
  local root = vim.uv.cwd() .. "/"
  for name in vim.fs.dir(folder) do
    local swap = folder .. "/" .. name
    local info = fn.swapinfo(swap)
    local file = info.fname and fn.fnamemodify(info.fname, ":p")
    if file and vim.startswith(file, root) and fn.filereadable(file) == 1 and swap_info(swap).pid == 0 then
      edit(base, file)
    end
  end
end

on("VimEnter", function()
  ensure_base()
  vim.o.hidden = true
  local first = api.nvim_win_get_buf(base)
  if not review then recover() end
  closing.restore()
  api.nvim_win_set_buf(base, scratch())
  if api.nvim_buf_is_valid(first) and replaceable(first) then api.nvim_buf_delete(first, {}) end
  -- Each pane draws its own status line and shares that row with messages.
  vim.o.hidden, vim.o.cmdheight, vim.o.laststatus = true, 1, 0
  vim.o.showmode, vim.o.showcmd, vim.o.ruler = false, false, false
  -- Plain Neovim would have shown these on the first screen.
  if own and #fn.glob(fn.stdpath("config") .. "/init.{lua,vim}", true, true) == 0 then
    M.notice("There is no configuration in " .. fn.fnamemodify(fn.stdpath("config"), ":~") .. ".\n\nPress any key to go on without.")
  end
  local errors = own and fn.execute("messages"):match("Error in .*")
  if errors then M.notice("Neovim started with errors.\n\n" .. errors .. "\n\nPress any key to go on. :messages shows them again.") end
  vim.schedule(function()
    colors = theme()
    broadcast("ready")
  end)
end, { once = true, nested = true }) -- nested: recovered files need their own events
on("VimLeavePre", function()
  if review then pcall(review.quit) end -- Rex answers it only while the panes are there.
  if vim.v.dying == 0 then broadcast("quit") end
end)
