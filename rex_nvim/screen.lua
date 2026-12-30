-- A multigrid screen. Coordinates here and in the Neovim protocol are
-- zero-based. Only the final runs sent to rex.tui use one-based columns.
local screen = { events = {} }
local events = screen.events
local grids, attributes = {}, {}
local foreground, background
-- Without termguicolors, colors are numbers in the theme of the Rex app, and no
-- color is that theme's own text or background. As the other of the two, for a
-- cursor or reversed text, the ends of its shades are close enough.
local full_color, darkest, lightest = true, 16, 231
local cursor, messages
local blank = { " ", 0 }
local modes, mode = {}, 0

function events.mode_info_set(_, info)
  modes = info
end

function events.mode_change(_, index)
  mode = index
end

-- Position notifications can precede the first resize during UI startup.
local function ensure(id)
  if not grids[id] then grids[id] = { id = id, rows = {}, width = 0, height = 0 } end
  return grids[id]
end

local function color(value)
  if value and value >= 0 then return full_color and ("#%06x"):format(value) or value end
end

function events.option_set(name, value)
  if name == "termguicolors" then full_color = value end
end

function events.default_colors_set(fg, bg)
  foreground, background = color(fg), color(bg)
end

function events.hl_attr_define(id, rgb, terminal)
  attributes[id] = { [true] = rgb, [false] = terminal }
end

-- Neovim leaves it to the UI to draw a window with 'winblend'. What is below
-- shows through the blanks of a backdrop. A popup that is only slightly
-- transparent would be hard to read that way, so it is not transparent at all.
local function see_through(cell)
  local attribute = cell[1] == " " and attributes[cell[2]]
  return attribute and (attribute[true].blend or 0) >= 50
end

local function style(id)
  local rgb = attributes[id] and attributes[id][full_color] or {}
  local fg = color(rgb.foreground) or full_color and foreground or nil
  local bg = color(rgb.background) or full_color and background or nil
  if rgb.reverse and full_color then fg, bg = bg, fg
  elseif rgb.reverse then fg, bg = bg or darkest, fg or lightest end
  local underline = rgb.undercurl and "curly" or rgb.underdouble and "double"
    or (rgb.underline or rgb.underdotted or rgb.underdashed) and true or nil
  return {
    fg = fg, bg = bg, bold = rgb.bold, italic = rgb.italic, strikethrough = rgb.strikethrough,
    underline = underline, link = rgb.url,
  }
end

function events.grid_resize(id, width, height)
  local grid = ensure(id)
  grid.width, grid.height = width, height
end

function events.grid_clear(id)
  ensure(id).rows = {}
end

function events.grid_destroy(id)
  if messages == grids[id] then messages = nil end
  grids[id] = nil
end

function events.grid_cursor_goto(id, row, col)
  cursor = { id = id, x = col, y = row }
end

function events.grid_line(id, row, col, cells)
  local rows = grids[id].rows
  local line = rows[row] or {}
  local hl = 0
  for _, cell in ipairs(cells) do
    hl = cell[2] or hl
    local entry = { cell[1], hl }
    for _ = 1, cell[3] or 1 do
      line[col] = entry
      col = col + 1
    end
  end
  rows[row] = line
end

function events.grid_scroll(id, top, bottom, left, right, delta)
  local rows = grids[id].rows
  local first, last, step = top, bottom - 1, 1
  if delta < 0 then first, last, step = last, first, -1 end
  for y = first, last, step do
    local src = y + delta
    local from = src >= top and src < bottom and rows[src] or {}
    local line = rows[y] or {}
    for x = left, right - 1 do line[x] = from[x] end
    rows[y] = line
  end
end

function events.win_pos(id, win, row, col)
  local grid = ensure(id)
  grid.win, grid.kind, grid.x, grid.y = win, "normal", col, row
end

function events.win_external_pos(id, win)
  local grid = ensure(id)
  grid.win, grid.kind, grid.x, grid.y = win, "external", 0, 0
end

function events.win_float_pos(id, win, _, parent, row, col, mouse, zindex, order, screen_row, screen_col)
  local grid = ensure(id)
  grid.win, grid.kind, grid.parent = win, "float", parent
  grid.x, grid.y = screen_col or math.floor(col), screen_row or math.floor(row)
  grid.mouse, grid.order = mouse, order or zindex
end

function events.win_hide(id)
  if grids[id] then grids[id].kind = nil end
end
events.win_close = events.win_hide

function events.msg_set_pos(id, row, _, _, _, order)
  messages = ensure(id)
  messages.x, messages.y, messages.order = 0, row, order or 200
end

-- With 'cmdheight' at 1 the message grid always covers the last row. Leave
-- that row to the status line unless there is something to read or to type.
-- The second result is the text of a message that nobody has to answer.
local function has_message()
  if not (messages and grids[1] and messages.y < grids[1].height) then return false end
  if messages.y < grids[1].height - 1 or cursor and cursor.id == messages.id then return true end
  local row, text = messages.rows[0] or {}, {}
  for x = 0, messages.width - 1 do text[x + 1] = row[x] and row[x][1] or " " end
  text = vim.trim(table.concat(text))
  -- A leading colon is a command that has run and printed nothing.
  if text == "" or text:sub(1, 1) == ":" then return false end
  return true, text
end

-- The size Neovim is really using.
function screen.size()
  if grids[1] then return grids[1].width, grids[1].height end
end

function screen.message()
  return select(2, has_message())
end

-- The popup that this one hangs from, if that is placed on the whole screen (grid
-- 1) and not at a window or the cursor.
local function root_of(grid)
  while grid and grid.kind == "float" do
    if grid.parent == 1 then return grid end
    grid = grids[grid.parent]
  end
end

-- Whether a popup is next to an area, with at most one cell between them. One that
-- is on top of it is something else, such as a question.
local function beside(grid, left, top, right, bottom)
  local x = math.max(grid.x - right, left - grid.x - grid.width)
  local y = math.max(grid.y - bottom, top - grid.y - grid.height)
  return math.max(x, y) >= 0 and math.max(x, y) <= 1
end

--- The part of the screen taken by a popup, by default the one with the cursor,
--- together with those that make it up: all that hang from it, and those beside it
--- that can have the cursor too, such as the preview of a picker.
local latest
function screen.popup(popup)
  local current = cursor and grids[cursor.id]
  if current and current ~= messages then latest = root_of(current) end
  popup = popup or latest
  if not popup or popup.kind ~= "float" then return end
  local left, top, right, bottom = popup.x, popup.y, popup.x + popup.width, popup.y + popup.height
  local members, grown = { [popup] = true }, true
  while grown do
    grown = false
    for _, grid in pairs(grids) do
      local root = not members[grid] and grid.width > 0 and root_of(grid)
      if root and (members[root] or grid.mouse and beside(grid, left, top, right, bottom)) then
        members[grid], members[root], grown = true, true, true
        left, right = math.min(left, grid.x, root.x), math.max(right, grid.x + grid.width, root.x + root.width)
        top, bottom = math.min(top, grid.y, root.y), math.max(bottom, grid.y + grid.height, root.y + root.height)
      end
    end
  end
  left, top = math.max(0, left), math.max(0, top)
  right, bottom = math.min(grids[1].width, right), math.min(grids[1].height, bottom)
  return { root = popup, x = left, y = top, width = right - left, height = bottom - top }
end

local function stack(view)
  local state, layers, overlays = view.state, {}, {}
  -- The base layout is only visible while Neovim insists on a window that
  -- cannot be a pane, such as the command-line window.
  if state.base then layers[1] = grids[1] end
  for _, grid in pairs(grids) do
    if state.base and grid.kind == "normal"
        or not state.base and grid.kind == "external" and grid.win == state.window then
      layers[#layers + 1] = grid
    elseif grid.kind == "float" and state.active and not view.moving then
      overlays[#overlays + 1] = grid
    end
  end
  if state.active and (has_message()) then
    overlays[#overlays + 1] = messages
  end
  table.sort(overlays, function(a, b) return a.order < b.order end)
  vim.list_extend(layers, overlays)
  return layers
end

local function position(grid, view)
  if grid == messages then
    return 0, view.height - (grids[1].height - messages.y)
  elseif grid.kind == "float" then
    local left, top = grid.x - (view.box and view.box.x or 0), grid.y - (view.box and view.box.y or 0)
    return math.max(0, math.min(left, view.width - grid.width)), math.max(0, math.min(top, view.height - grid.height))
  end
  return grid.x or 0, grid.y or 0
end

function screen.hit(view, x, y)
  local layers = stack(view)
  for i = #layers, 1, -1 do
    local grid = layers[i]
    local left, top = position(grid, view)
    if grid.mouse ~= false and grid ~= messages and x >= left and y >= top
        and x < left + grid.width and y < top + grid.height then
      return grid.id, y - top, x - left
    end
  end
end

-- Merge adjacent cells of the same style, keeping explicit cell positions.
-- A wide glyph is followed by an empty continuation cell in grid_line.
local function runs(row, width, styles)
  local output, text, previous, start = {}, {}, nil, 1
  local function finish()
    if not previous then return end
    local key = tostring(previous)
    if not styles[key] then styles[key] = style(previous) end
    output[#output + 1] = { start, table.concat(text), key }
  end
  for x = 0, width - 1 do
    local cell = row[x] or blank
    if previous ~= cell[2] then
      finish()
      text, start, previous = {}, x + 1, cell[2]
    end
    text[#text + 1] = cell[1]
  end
  finish()
  return output
end

-- Rex draws no hardware cursor for a plugin, so the shape has to be a cell:
-- a block in normal mode, an underline for operators, a tinted cell to insert.
local function cursor_style(status)
  local info = modes[mode + 1] or {}
  if info.cursor_shape == "horizontal" then
    return { fg = full_color and foreground or nil, bg = full_color and background or nil, underline = true, bold = true }
  end
  local accent = info.cursor_shape == "vertical" and status and status.insert
  if not full_color then return { fg = darkest, bg = accent or lightest } end
  return { fg = background or "#000000", bg = accent or foreground or "#ffffff" }
end

local function status_runs(status, width, styles, line)
  local column = 1
  for side, segments in ipairs({ status.left or {}, status.right or {} }) do
    if side == 2 then
      local size = 0
      for _, segment in ipairs(segments) do size = size + vim.fn.strdisplaywidth(segment[1]) end
      if width - size + 1 <= column then return end
      line[#line + 1] = { column, (" "):rep(width - size + 1 - column), "status" }
      column = width - size + 1
    end
    for _, segment in ipairs(segments) do
      local text, room = segment[1], width - column + 1
      if room <= 0 then return end
      while vim.fn.strdisplaywidth(text) > room do text = vim.fn.strcharpart(text, 0, vim.fn.strchars(text) - 1) end
      local key = "s" .. (segment[2] or "") .. (segment[3] or "") .. (segment[4] and "b" or "")
      styles[key] = { fg = segment[2], bg = segment[3] or status.bg, bold = segment[4] }
      line[#line + 1] = { column, text, key }
      column = column + vim.fn.strdisplaywidth(text)
    end
  end
end

function screen.render(id, view)
  local state = view.state
  if not state or not grids[1] then return end
  local width, height = view.width, view.height
  local frame = { id = id, state = state, lines = {}, styles = {} }
  local canvas = {}
  for y = 0, height - 1 do canvas[y] = {} end
  state.grid = nil
  local prompt = false
  for _, grid in ipairs(stack(view)) do
    local left, top = position(grid, view)
    if grid.win == state.window then
      state.grid = grid.id
      state.width, state.height = grid.width, grid.height
    end
    if top + grid.height >= height then prompt = true end
    for y = math.max(0, -top), math.min(grid.height, height - top) - 1 do
      local row, dst = grid.rows[y] or {}, canvas[top + y]
      for x = math.max(0, -left), math.min(grid.width, width - left) - 1 do
        local cell = row[x] or blank
        if not see_through(cell) then dst[left + x] = cell end
      end
    end
    if state.active and cursor and cursor.id == grid.id then
      local x, y = left + cursor.x, top + cursor.y
      if x >= 0 and x < width and y >= 0 and y < height then frame.cursor = { x + 1, y + 1 } end
    end
  end
  if not state.grid and not state.base then return end
  if frame.cursor then
    local cell = canvas[frame.cursor[2] - 1][frame.cursor[1] - 1] or blank
    frame.cursor[3] = cell[1] ~= "" and cell[1] or " "
    frame.styles.cursor = cursor_style(state.status)
  end
  for y = 0, height - 1 do
    frame.lines[y + 1] = runs(canvas[y], width, frame.styles)
  end
  -- The last row is the status line unless a prompt or a float covers it.
  if state.status and not prompt then
    frame.styles.status = { fg = full_color and foreground or nil, bg = state.status.bg }
    frame.lines[height] = {}
    status_runs(state.status, width, frame.styles, frame.lines[height])
  end
  return frame
end

return screen
