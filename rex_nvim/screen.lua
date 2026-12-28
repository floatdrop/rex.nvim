-- A multigrid screen. Coordinates here and in the Neovim protocol are
-- zero-based. Only the final runs sent to rex.tui use one-based columns.
local screen = {}
local grids, attributes = {}, {}
local foreground, background
local cursor, messages
local blank = { " ", 0 }
local mode = "NORMAL"

function screen.mode_change(name)
  mode = name:upper()
end

-- Position notifications can precede the first resize during UI startup.
local function ensure(id)
  if not grids[id] then grids[id] = { id = id, rows = {}, width = 0, height = 0 } end
  return grids[id]
end

local function color(value)
  if value and value >= 0 then return ("#%06x"):format(value) end
end

function screen.default_colors_set(fg, bg)
  foreground, background = color(fg), color(bg)
end

function screen.hl_attr_define(id, rgb)
  attributes[id] = rgb
end

local function style(id)
  local rgb = attributes[id] or {}
  local fg = color(rgb.foreground) or foreground
  local bg = color(rgb.background) or background
  if rgb.reverse then fg, bg = bg, fg end
  return { fg = fg, bg = bg, bold = rgb.bold, italic = rgb.italic, underline = rgb.underline or rgb.undercurl }
end

function screen.grid_resize(id, width, height)
  local grid = ensure(id)
  grid.width, grid.height = width, height
end

function screen.grid_clear(id)
  grids[id].rows = {}
end

function screen.grid_destroy(id)
  if messages == grids[id] then messages = nil end
  grids[id] = nil
end

function screen.grid_cursor_goto(id, row, col)
  cursor = { id = id, x = col, y = row }
end

function screen.grid_line(id, row, col, cells)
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

function screen.grid_scroll(id, top, bottom, left, right, delta)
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

function screen.win_pos(id, win, row, col)
  local grid = ensure(id)
  grid.win, grid.kind, grid.x, grid.y = win, "normal", col, row
end

function screen.win_external_pos(id, win)
  local grid = ensure(id)
  grid.win, grid.kind, grid.x, grid.y = win, "external", 0, 0
end

function screen.win_float_pos(id, win, _, _, row, col, mouse, zindex, order, screen_row, screen_col)
  local grid = ensure(id)
  grid.win, grid.kind = win, "float"
  grid.x, grid.y = screen_col or math.floor(col), screen_row or math.floor(row)
  grid.mouse, grid.order = mouse, order or zindex
end

function screen.win_hide(id)
  if grids[id] then grids[id].kind = nil end
end
screen.win_close = screen.win_hide

function screen.msg_set_pos(id, row, _, _, _, order)
  messages = ensure(id)
  messages.x, messages.y, messages.order = 0, row, order or 200
end

local function stack(state)
  local layers, overlays = {}, {}
  if state.primary then layers[1] = grids[1] end
  for _, grid in pairs(grids) do
    if state.primary and grid.kind == "normal" or grid.kind == "external" and grid.win == state.window then
      layers[#layers + 1] = grid
    elseif grid.kind == "float" and state.active then
      overlays[#overlays + 1] = grid
    end
  end
  if state.active and messages and messages.y < grids[1].height then
    overlays[#overlays + 1] = messages
  end
  table.sort(overlays, function(a, b) return a.order < b.order end)
  vim.list_extend(layers, overlays)
  return layers
end

local function position(grid, width, height)
  if grid == messages then
    return 0, height - (grids[1].height - messages.y)
  elseif grid.kind == "float" then
    return math.max(0, math.min(grid.x, width - grid.width)), math.max(0, math.min(grid.y, height - grid.height))
  end
  return grid.x or 0, grid.y or 0
end

function screen.hit(view, x, y)
  local layers = stack(view.state)
  for i = #layers, 1, -1 do
    local grid = layers[i]
    local left, top = position(grid, view.width, view.height)
    if grid.mouse ~= false and grid ~= messages and x >= left and y >= top
        and x < left + grid.width and y < top + grid.height then
      return grid.id, y - top, x - left, grid.kind == "normal" and grid.win or nil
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

function screen.render(id, view)
  local state = view.state
  if not state or not grids[1] then return end
  local width, height = view.width, view.height
  local frame = { id = id, state = state, path = state.path, lines = {}, styles = {} }
  local canvas = {}
  for y = 0, height - 1 do canvas[y] = {} end
  for _, grid in ipairs(stack(state)) do
    local left, top = position(grid, width, height)
    if grid.win == state.window then
      state.grid = grid.id
      state.width, state.height = grid.width, grid.height
    end
    for y = math.max(0, -top), math.min(grid.height, height - top) - 1 do
      local row, dst = grid.rows[y] or {}, canvas[top + y]
      for x = math.max(0, -left), math.min(grid.width, width - left) - 1 do
        dst[left + x] = row[x] or blank
      end
    end
    if state.active and cursor and cursor.id == grid.id then
      local x, y = left + cursor.x, top + cursor.y
      if x >= 0 and x < width and y >= 0 and y < height then
        local cell = canvas[y][x] or blank
        frame.cursor = { x + 1, y + 1, cell[1] }
      end
    end
  end
  if not state.grid then return end
  for y = 0, height - 1 do
    frame.lines[y + 1] = runs(canvas[y], width, frame.styles)
  end
  if not state.primary and not (state.active and messages and cursor and cursor.id == messages.id) then
    frame.status = (state.active and mode .. "  " or "") .. vim.fn.fnamemodify(state.path, ":~:.")
      .. (state.modified and " [+]" or "")
  end
  return frame
end

return screen
