local layout = {}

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

function layout.open(session, editor_id, anchor, request)
  local block = rex.layout.block {
    flavor = "dev.floatdrop.rex.nvim.view",
    options = {
      editor_id = editor_id, primary = request.primary,
      path = request.path, buffer = request.buffer,
    },
  }
  if request.kind == "tab" then
    local name = (request.path or ""):match("[^/]+$") or "Neovim"
    return create(session, "session.new_window", {
      layout = block, window_label = rex.text.truncate(name:gsub("%c", "?"), 80),
    })
  end
  return create(session, "session.new_split", {
    anchor_id = anchor, layout = block, focus = true, side = "after",
    direction = request.kind == "below" and "vertical" or "horizontal", ratio = request.ratio or 0.5,
  })
end

function layout.from_view(view, request)
  local editor = view.cache.editor
  local session, id = editor.session, view.options.editor_id
  if request.kind ~= "tree" then
    return layout.open(session, id, view.id, request)
  end
  if editor.tree then return layout.focus(session, editor.tree.id) end
  return create(session, "session.new_split", {
    anchor_id = view.id, direction = "horizontal", side = "before", focus = true, ratio = 0.23,
    layout = rex.layout.block {
      flavor = "dev.floatdrop.rex.nvim.tree",
      options = { root = editor.root, editor_id = id, session_id = session },
    },
  })
end

return layout
