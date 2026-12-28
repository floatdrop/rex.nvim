local layout = require("rex_nvim.layout")
local plain = rex.tui.style {}
local default = setmetatable({ selected = rex.tui.style { reverse = true } }, { __index = function() return plain end })
local marks = { added = "A", changed = "M", removed = "D", error = "!" }
local hint, clicked_hint = "a add  r rename  d delete  ?", "↵ open  v s split  t tab  ?"
local double_click = 0.5 -- Seconds, as macOS has it by default
local help = {
  "↵ l   open, like a double click", "h     collapse", "v s t open right, below, in a tab", "a     add (end with / for a folder)",
  "r     rename or move", "d     delete", "y     copy path", "u     upload from another computer", "R     reload",
  "drag  move, or drop files to copy",
}

local function parent(path) return path:match("^(.+)/[^/]+$") or "/" end
local function name_of(path) return path:match("[^/]+$") or path end
local function inside(path, folder) return path == folder or path:sub(1, #folder + 1) == folder .. "/" end

local function list(tree, path, depth, rows)
  local entries, err = rex.fs.list(path)
  if not entries then
    if depth == 0 then tree.error = err end
    return
  end
  local items = {}
  for _, entry in ipairs(entries) do
    if entry.name ~= ".git" and entry.name ~= ".DS_Store" then
      local item = { path = path:gsub("/$", "") .. "/" .. entry.name, name = entry.name, depth = depth }
      local kind = entry.kind
      if kind ~= "file" and kind ~= "directory" then
        local target = rex.fs.stat(item.path)
        kind = target and target.kind or "file"
      end
      item.directory = kind == "directory"
      items[#items + 1] = item
    end
  end
  table.sort(items, function(a, b)
    if a.directory ~= b.directory then return a.directory end
    return a.name:lower() < b.name:lower()
  end)
  for _, item in ipairs(items) do
    rows[#rows + 1] = item
    if item.directory and tree.expanded[item.path] then list(tree, item.path, depth + 1, rows) end
  end
end

return function(plugin)
  local function files(self, request)
    plugin.send(self, { files = request, global = true })
  end

  local function watch(self)
    local tree, dirs = self.cache, { self.options.root }
    for _, row in ipairs(tree.rows) do
      if row.directory and tree.expanded[row.path] then dirs[#dirs + 1] = row.path end
    end
    files(self, { watch = dirs })
    tree.watched = table.concat(dirs, "\n")
  end

  -- Read the visible folders again, keeping the selection on the same item.
  local function build(self, select)
    local tree, rows = self.cache, {}
    local current = tree.rows[tree.row]
    select = select or current and current.path
    list(tree, self.options.root, 0, rows)
    tree.rows = rows
    tree.row = math.max(1, math.min(tree.row, #rows))
    for i, row in ipairs(rows) do
      if row.path == select then tree.row = i end
    end
    local dirs, expanded = { self.options.root }, {}
    for _, row in ipairs(rows) do
      if row.directory and tree.expanded[row.path] then
        dirs[#dirs + 1], expanded[#expanded + 1] = row.path, row.path
      end
    end
    self.state.expanded = expanded
    self.state.selected = rows[tree.row] and rows[tree.row].path
    if table.concat(dirs, "\n") ~= tree.watched then watch(self) end
    self:redraw()
  end

  local function reveal(self, path)
    if not inside(path, self.options.root) then return end
    local folder = parent(path)
    while inside(folder, self.options.root) and folder ~= self.options.root do
      self.cache.expanded[folder] = true
      folder = parent(folder)
    end
    build(self, path)
  end

  local function prompt(self, label, text, submit)
    self.cache.prompt = { label = label, field = rex.tui.field { text = text }, submit = submit }
  end

  local function confirm(self, question, request)
    prompt(self, question .. "? y/n ", "", function(text)
      if text:lower() == "y" then files(self, request) end
    end)
    self.cache.prompt.confirm = true
  end

  local function receive(self, message)
    local tree = self.cache
    if message.git then tree.git = message.git end
    if message.error then tree.error = message.error end
    if message.forever then
      confirm(self, "no trash, erase " .. name_of(message.forever), { op = "delete", path = message.forever, forever = true })
      self:redraw()
    end
    if message.reveal then
      tree.error = nil
      reveal(self, message.reveal)
    elseif message.changed then
      build(self)
    end
    self:redraw()
  end

  local function toggle(self, node, expand)
    local tree = self.cache
    if expand == nil then expand = not tree.expanded[node.path] end
    tree.expanded[node.path] = expand or nil
    build(self)
  end

  -- Return the pane a click should use: the active one if it is in this tab.
  local function panes(self)
    local editor = self.cache.editor
    local result, err = rex.call("session.list_blocks", { session_id = self.options.session_id })
    if not result then return nil, err end
    local here, target
    for _, block in ipairs(result.blocks) do
      if block.block_id == self.id then here = block.window_id end
    end
    for _, block in ipairs(result.blocks) do
      local view = editor.views[block.block_id]
      if view and block.window_id == here and not view.options.token then
        local state = view.cache.frame and view.cache.frame.state
        if not target or state and state.active then target = view end
      end
    end
    return target
  end

  local function open(self, node, kind)
    local session, editor = self.options.session_id, self.cache.editor
    if not kind then
      for id, view in pairs(editor.views) do
        if view.state.path == node.path then return layout.focus(session, id) end
      end
    end
    local target, err = panes(self)
    if err then return nil, err end
    if target and not kind then
      plugin.send(target, { path = node.path })
      return layout.focus(session, target.id)
    end
    return layout.open(session, self.options.editor_id, target and target.id or self.id, {
      path = node.path, kind = kind or "right", ratio = not target and 0.2 or 0.5,
    })
  end

  local actions = {}

  local function activate(self, kind)
    local tree = self.cache
    local node = tree.rows[tree.row]
    if not node then return end
    if node.directory then
      if not kind then toggle(self, node) end
      return
    end
    tree.clicked = nil
    local _, err = open(self, node, kind)
    tree.error = err
  end

  -- One click only selects a file, and the tree keeps the focus, so that a key
  -- can say where to open it. Rex does not report double clicks.
  local function click(self, node)
    local tree, now = self.cache, rex.time.monotonic()
    self.state.selected = node.path
    local last = tree.clicked
    if node.directory or last and last.path == node.path and now - last.at < double_click then return activate(self) end
    tree.clicked, tree.error = { path = node.path, at = now }, nil
    layout.focus(self.options.session_id, self.id)
  end

  local function move_row(self, delta)
    local tree = self.cache
    tree.row = math.max(1, math.min(#tree.rows, tree.row + delta))
    self.state.selected = tree.rows[tree.row] and tree.rows[tree.row].path
  end

  local function folder_of(self, node)
    if not node then return self.options.root end
    return node.directory and node.path or parent(node.path)
  end

  function actions.j(self) move_row(self, 1) end
  function actions.k(self) move_row(self, -1) end
  actions.down, actions.up = actions.j, actions.k
  function actions.enter(self) activate(self) end
  function actions.v(self) activate(self, "right") end
  function actions.s(self) activate(self, "below") end
  function actions.t(self) activate(self, "tab") end
  function actions.R(self) build(self) end
  actions["?"] = function(self) self.cache.help = true end

  function actions.l(self, node)
    if node and not (node.directory and self.cache.expanded[node.path]) then activate(self) end
  end

  function actions.h(self, node)
    if not node then return end
    if node.directory and self.cache.expanded[node.path] then return toggle(self, node, false) end
    for i, row in ipairs(self.cache.rows) do
      if row.path == parent(node.path) then self.cache.row = i end
    end
  end

  function actions.y(self, node)
    if not node then return end
    self:copy(node.path)
    self.cache.error = "Copied " .. node.name
  end

  function actions.a(self, node)
    local folder = node and node.directory and self.cache.expanded[node.path] and node.path
      or node and parent(node.path) or self.options.root
    prompt(self, "add: ", "", function(text)
      files(self, { op = "create", path = folder .. "/" .. text })
    end)
  end

  function actions.r(self, node)
    if not node then return end
    prompt(self, "rename: ", node.name, function(text)
      local target = text:sub(1, 1) == "/" and text or parent(node.path) .. "/" .. text
      files(self, { op = "move", from = node.path, to = target })
    end)
  end

  function actions.d(self, node)
    if not node then return end
    confirm(self, "delete " .. node.name, { op = "delete", path = node.path })
  end

  -- Only Rex's own blocks can receive a file from another computer. Its file
  -- browser does, so open one on the selected folder.
  function actions.u(self, node)
    local _, err = layout.open(self.options.session_id, self.options.editor_id, self.id, {
      kind = "layer", block = rex.layout.block {
        flavor = "com.superlogical.fs.browser", options = { working_dir = folder_of(self, node) },
      },
    })
    self.cache.error = err
  end

  -- The last mouse and drag events, for the state method. What an app sends
  -- while dragging is not documented and cannot be seen otherwise.
  local function note(tree, text)
    local trace = tree.trace
    if trace[#trace] == text then return end
    trace[#trace + 1] = text
    if #trace > 30 then table.remove(trace, 1) end
  end

  local function node_at(tree, at)
    if not at or type(at.y) ~= "number" or not tree.height or at.y < 0 or at.y >= tree.height then return end
    return tree.rows[tree.first + at.y]
  end

  local function drop(self, items, at, elsewhere)
    local tree = self.cache
    local folder = folder_of(self, node_at(tree, at))
    note(tree, "drop " .. #items .. (at and "" or " without a position"))
    tree.pressed, tree.error = nil, nil
    local paths = {}
    for _, item in ipairs(items) do
      if item.path then paths[#paths + 1] = item.path end
    end
    if #paths > 0 then files(self, { op = "copy", paths = paths, folder = folder }) end
    if elsewhere then tree.error = "From another computer: press u, drop there" end
    self:redraw()
  end

  -- Moving files by dragging uses mouse events. The tree cannot offer Rex's own
  -- drags: they need a data ref, which a Lua block has no way to serve, and Rex
  -- would then keep the mouse without ever reporting the drop.
  local function carry(self, event)
    local tree = self.cache
    -- A pointer outside the pane can be reported at its edge, so that cancels.
    local inside_tree = event.x > 1 and event.x < (tree.width or 0) and event.y >= 1 and event.y <= tree.height
    local target = inside_tree and folder_of(self, tree.rows[tree.first + event.y - 1])
    if target and (target == parent(tree.carried) or inside(target, tree.carried)) then target = nil end
    if event.kind == "move" then
      tree.target, tree.pointer = target, inside_tree and { x = event.x, y = event.y } or nil
    else
      if target then files(self, { op = "move", from = tree.carried, to = target .. "/" .. name_of(tree.carried) }) end
      tree.carried, tree.target = nil, nil
    end
  end

  local function prompt_key(self, event)
    local tree = self.cache
    local input = tree.prompt
    if event.key == "esc" then
      tree.prompt = nil
    elseif input.confirm then
      tree.prompt = nil
      input.submit(event.text or event.key)
    elseif event.key == "enter" then
      tree.prompt = nil
      if input.field.text ~= "" then input.submit(input.field.text) end
    else
      input.field:key(event)
    end
  end

  rex.block_type {
    name = "dev.floatdrop.rex.nvim.tree",
    title = "rex.nvim files",
    options = {
      type = "object", required = { "root", "editor_id", "session_id" },
      properties = {
        root = { type = "string" }, editor_id = { type = "string" }, session_id = { type = "string" },
      },
    },
    create = function(self)
      local tree = self.cache
      tree.editor = plugin.editor_for(self.options.editor_id)
      tree.editor.tree = self
      tree.rows, tree.first, tree.row, tree.git, tree.expanded, tree.trace = {}, 1, 1, {}, {}, {}
      tree.receive, tree.follow, tree.watch = receive, reveal, watch
      for _, path in ipairs(self.state.expanded or {}) do tree.expanded[path] = true end
      self:set_title("\243\176\137\139 " .. name_of(self.options.root)) -- U+F024B, a folder
      build(self, self.state.selected)
    end,
    close = function(self)
      local editor = self.cache.editor
      -- Another tree may have taken its place already.
      if editor.tree == self then editor.tree = nil end
      plugin.release(editor)
    end,
    methods = {
      drop = plugin.drop_method(drop),
      state = {
        description = "Visible files with their git status, the selected path, and the last message.",
        run = function(self)
          local tree, rows = self.cache, rex.json.array({})
          for i, row in ipairs(tree.rows) do
            rows[i] = {
              path = row.path, directory = row.directory, status = tree.git[row.path],
              expanded = row.directory and tree.expanded[row.path] or nil,
            }
          end
          return { root = self.options.root, rows = rows, selected = self.state.selected, message = tree.error,
            trace = rex.json.array(tree.trace) }
        end,
      },
    },
    on = {
      paste = function(self, event)
        local input = self.cache.prompt
        if input and not input.confirm then input.field:insert((event.text:gsub("%c", ""))) end
      end,
      mouse = function(self, event)
        local tree = self.cache
        if event.kind == "wheel" then return move_row(self, (event.dy or 0) * 3) end
        if event.button ~= "left" then return end
        local row = tree.first + event.y - 1
        note(tree, event.kind .. " " .. event.x .. "," .. event.y)
        if event.kind == "press" then
          tree.pressed, tree.carried, tree.target = nil, nil, nil
          if event.y <= tree.height and tree.rows[row] then
            tree.row, tree.pressed, tree.prompt, tree.help = row, tree.rows[row].path, nil, nil
          end
        elseif tree.carried then
          carry(self, event)
        elseif tree.pressed and tree.rows[row] and tree.rows[row].path == tree.pressed then
          if event.kind == "release" then
            tree.pressed = nil
            click(self, tree.rows[row])
          end
        elseif tree.pressed then
          tree.carried, tree.pressed, tree.error = tree.pressed, nil, nil
          carry(self, event)
        end
      end,
    },
    key = function(self, event)
      local tree = self.cache
      if tree.prompt then return prompt_key(self, event) end
      if tree.carried and event.key == "esc" then
        tree.carried, tree.target = nil, nil
        return
      end
      tree.error, tree.help = nil, nil
      local key = event.text and event.text ~= "" and event.text or event.key
      local action = actions[key] or actions[event.key]
      if action then action(self, tree.rows[tree.row]) end
    end,
    draw = function(self, frame)
      local tree, theme = self.cache, self.cache.editor.theme or default
      local width = frame.width
      tree.width, tree.height = width, math.max(0, frame.height - 1)
      tree.first = math.max(1, math.min(tree.first, tree.row, #tree.rows - tree.height + 1), tree.row - tree.height + 1)
      for line = 1, tree.height do
        local node = tree.rows[tree.first + line - 1]
        local text, style, used = "", theme.file, 0
        if tree.help then
          text = help[line] and " " .. help[line] or ""
        elseif node then
          local status = tree.git[node.path]
          local marker = node.directory and (tree.expanded[node.path] and "▾ " or "▸ ") or "  "
          text = " " .. ("  "):rep(node.depth) .. marker .. node.name:gsub("%c", "?")
          used = rex.text.width(text)
          if marks[status] and not node.directory then
            text = rex.text.pad(rex.text.truncate(text, width - 3), width - 2) .. marks[status]
          end
          -- While dragging, mark everything in the folder that would receive the
          -- file. Its name alone can be far from the pointer, or out of view.
          local selected
          if tree.carried then selected = node.path == tree.carried
          else selected = tree.first + line - 1 == tree.row end
          style = selected and theme.selected
            or tree.carried and tree.target and inside(node.path, tree.target) and theme.target
            or node.path == tree.editor.active_path and theme.active
            or status and theme[status] or node.directory and theme.directory or theme.file
        end
        frame:print(1, line, style(rex.text.pad(rex.text.truncate(text, width), width)))
        if tree.carried and tree.pointer and tree.pointer.y == line then
          -- Next to the pointer, but not over the name in that row.
          local label = rex.text.truncate(" " .. name_of(tree.carried):gsub("%c", "?") .. " ", width)
          local x = math.min(math.max(tree.pointer.x, used) + 2, width - rex.text.width(label) + 1)
          frame:print(math.max(1, x), line, theme.selected(label))
        end
      end
      local input = tree.prompt
      if input then
        local bar = frame:cut_bottom(1)
        local label = rex.text.truncate(" " .. input.label, width)
        bar:print(1, 1, theme.prompt(rex.text.pad(label, width)))
        if not input.confirm then
          bar:cut_left(rex.text.width(label))
          bar:field(input.field)
        end
        return
      end
      local failure = tree.error or tree.editor.error
      local moving = tree.carried and (tree.target
        and "move to " .. (tree.target == self.options.root and "the top folder" or name_of(tree.target)) or "drag to a folder")
      local node = tree.rows[tree.row]
      local keys = tree.clicked and node and node.path == tree.clicked.path and clicked_hint or hint
      local text = rex.text.truncate(" " .. (moving or failure or keys), width)
      frame:print(1, frame.height, (failure and theme.prompt or theme.status)(rex.text.pad(text, width)))
    end,
  }
end
