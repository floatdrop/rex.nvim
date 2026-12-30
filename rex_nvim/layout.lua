local layout = { side = 0.2 } -- the share of a tab that a sidebar gets
local prefix = "dev.floatdrop.rex.nvim."

-- A long-lived plugin connection owns the panes it creates. Transfer size
-- negotiation to the displaying client as soon as the layout is ready.
local function create(session, method, request)
  request.session_id = session
  local result, err = rex.call(method, request)
  if not result then return nil, err end
  return rex.call("session.disown_block", { session_id = session, block_ids = result.block_ids })
end

function layout.focus(session, id)
  return rex.call("session.focus_block", { session_id = session, block_id = id })
end

-- Normally we put the shell next to a tile we are about to close. If
-- the app closed every tile at once, Rex needs a temporary anchor: neither
-- new_split nor new_window accepts an existing block in its layout.
local function replacement(session, shell)
  local blank = rex.layout.block { flavor = "com.superlogical.fs.fs" }
  local place = shell.beside
  if place then
    local result = rex.call("session.new_split", {
      session_id = session, anchor_id = place.anchor_id, direction = place.direction,
      side = place.side, ratio = place.ratio, layout = blank,
    })
    if result then return result end
  end
  return rex.call("session.new_window", {
    session_id = session, window_label = shell.label, layout = blank, focus = false,
  })
end

-- For :q, look for a surviving split before restoring. :qa and the disappearance
-- of the last view in Rex both return the shell unconditionally. A closed view
-- kept for undo is still in editor.views, so only count panes in the layout.
function layout.restore(editor, closing)
  local shell, session = editor.shell, editor.session
  if not shell or editor.state.returned or editor.restoring then return end
  local focused = editor.focus_layer == shell.layer_id
  local list = rex.call("session.list_blocks", { session_id = session })
  if not list then return end
  local anchor, parked
  for _, block in ipairs(list.blocks or {}) do
    local id = block.block_id
    if id == shell.block_id then parked = block.placement == "detached" end
    if block.layer_id == shell.layer_id then
      if editor.views[id] then
        if closing and closing ~= id then return end
        anchor = id
      elseif editor.tree and editor.tree.id == id or editor.outline and editor.outline.id == id then
        anchor = anchor or id
      end
    end
  end
  if not parked or editor.state.returned or editor.restoring then return end
  editor.restoring = true
  local function move(id)
    return rex.call("session.move_block", {
      session_id = session, block_id = shell.block_id, anchor_block_id = id,
    })
  end
  local moved, err
  if anchor then moved = move(anchor) end
  if not moved then
    -- The anchor can disappear between list_blocks and move_block.
    local temporary
    temporary, err = replacement(session, shell)
    if temporary then
      local id = temporary.block_ids[1]
      moved, err = move(id)
      rex.call("block.close", { session_id = session, block_id = id })
    end
  end
  if moved then
    -- An undoable close or :tabedit may outlive this invocation of nvim.
    editor.state.returned = true
    if focused then layout.focus(session, shell.block_id) end
  else
    rex.log("warn", "rex.nvim: could not restore " .. shell.block_id .. ": " .. tostring(err))
  end
  editor.restoring = nil
end

local function block_for(editor_id, request)
  local terminal = request.terminal
  if terminal then
    return rex.layout.block {
      flavor = "com.superlogical.terminal.shell",
      options = {
        command = terminal.command, cwd = terminal.cwd,
        exit = terminal.keep and { on_completion = false } or nil,
      },
    }
  end
  return rex.layout.block {
    flavor = prefix .. "view",
    options = {
      editor_id = editor_id, path = request.path, cursor = request.cursor, pid = request.pid,
      buffer = request.buffer, window = request.window, token = request.token, title = request.title,
      shortcut = request.shortcut, stay = request.stay, share = request.share,
    },
  }
end

function layout.open(session, editor_id, anchor, request)
  local block = request.block or block_for(editor_id, request)
  if request.kind == "tab" then
    local name = request.label or (request.path or ""):match("[^/]+$") or "Editor"
    return create(session, "session.new_window", {
      layout = block, window_label = rex.text.truncate((name:gsub("%c", "?")), 80),
    })
  elseif request.kind == "layer" then
    return create(session, "session.new_layer", {
      layout = block, focus = true, bounds = request.bounds or { x = 0.08, y = 0.08, w = 0.84, h = 0.84 },
    })
  end
  return create(session, "session.new_split", {
    anchor_id = anchor, layout = block, focus = not request.stay, side = request.before and "before" or "after",
    direction = request.kind == "below" and "vertical" or "horizontal", ratio = request.ratio or 0.5,
  })
end

--- Make the floating pane of a block larger or smaller around its center.
---@param by number[] factors for its width and height
function layout.resize(session, id, by)
  local view = rex.call("session.view", { session_id = session })
  for _, window in ipairs(view and view.windows or {}) do
    for _, layer in ipairs(window.layers) do
      for _, block in ipairs(layer.bounds and layer.blocks or {}) do
        if block.block_id == id then
          local x, y, width, height = unpack(layer.bounds)
          local w, h = math.min(1, width * by[1]), math.min(1, height * by[2])
          return rex.call("session.resize_layer", { session_id = session, layer_id = layer.layer_id, bounds = {
            x = math.max(0, math.min(1 - w, x + (width - w) / 2)), y = math.max(0, math.min(1 - h, y + (height - h) / 2)),
            w = w, h = h,
          } })
        end
      end
    end
  end
end

-- The tab that each pane is in.
local function tabs(session)
  local result, err = rex.call("session.list_blocks", { session_id = session })
  local found = {}
  for _, block in ipairs(result and result.blocks or {}) do found[block.block_id] = block.window_id end
  return found, err
end

-- Tree clicks and sidebar shortcuts use an editor in this tab, never a picker
-- or a pane that Rex is holding for undo. Prefer the active split.
function layout.target(sidebar)
  local tab, err = tabs(sidebar.cache.editor.session)
  local here, target = tab[sidebar.id]
  if not here then return nil, err end
  for id, view in pairs(sidebar.cache.editor.views) do
    if tab[id] == here and view ~= sidebar and not view.options.token then
      if id == sidebar.cache.editor.active then return view end
      target = target or view
    end
  end
  return target
end

function layout.from_view(view, request)
  local editor = view.cache.editor
  local session, id = editor.session, view.options.editor_id
  if request.kind == "navigate" then
    return rex.call("session.focus_direction", { session_id = session, direction = request.direction })
  elseif request.kind == "zoom" then
    return rex.call("session.zoom_block", { session_id = session, block_id = view.id })
  elseif request.kind ~= "tree" and request.kind ~= "outline" then
    return layout.open(session, id, view.id, request)
  end
  -- A project has one tree and one outline.
  local tab, pane, tree = tabs(session), editor[request.kind], editor.tree
  if pane then
    -- The outline belongs next to the code, so it comes along to another tab.
    local stays = request.kind == "tree" or tab[pane.id] == tab[view.id]
    local focused = stays and layout.focus(session, pane.id)
    if focused then return focused end
    -- Rex keeps a pane that a person closed for a while, outside of any window,
    -- so that they can undo it. The one they are asking for now replaces it.
    pane:close()
  end
  local place = { before = true, ratio = layout.side }
  if request.kind == "outline" then
    local below = tree and tab[tree.id] and tab[tree.id] == tab[view.id]
    place = below and { kind = "below", anchor = tree.id, ratio = 0.55 } or { ratio = 1 - layout.side }
  end
  place.block = rex.layout.block {
    flavor = prefix .. request.kind, options = { root = editor.root, editor_id = id, session_id = session },
  }
  return layout.open(session, id, place.anchor or view.id, place)
end

return layout
