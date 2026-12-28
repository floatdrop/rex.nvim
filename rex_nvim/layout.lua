local layout = {}
local prefix = "dev.floatdrop.rex.nvim."
local tree_share = 0.2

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
      buffer = request.buffer, window = request.window, token = request.token,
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
      layout = block, focus = true, bounds = { x = 0.08, y = 0.08, w = 0.84, h = 0.84 },
    })
  end
  return create(session, "session.new_split", {
    anchor_id = anchor, layout = block, focus = true, side = request.before and "before" or "after",
    direction = request.kind == "below" and "vertical" or "horizontal", ratio = request.ratio or 0.5,
  })
end

-- The tab that each pane is in.
local function tabs(session)
  local result, found = rex.call("session.list_blocks", { session_id = session }), {}
  for _, block in ipairs(result and result.blocks or {}) do found[block.block_id] = block.window_id end
  return found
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
  local place = { before = true, ratio = tree_share }
  if request.kind == "outline" then
    local below = tree and tab[tree.id] and tab[tree.id] == tab[view.id]
    place = below and { kind = "below", anchor = tree.id, ratio = 0.55 } or { ratio = 1 - tree_share }
  end
  place.block = rex.layout.block {
    flavor = prefix .. request.kind, options = { root = editor.root, editor_id = id, session_id = session },
  }
  return layout.open(session, id, place.anchor or view.id, place)
end

return layout
