local layout = require("rex_nvim.layout")
local copy_script = rex.fs.script_dir() .. "/copy.lua"
local nvim = os.getenv("REX_NVIM_BINARY") or "nvim"
local selected = rex.tui.style { fg = "#14191f", bg = "#9ddace", bold = true }
local folder = rex.tui.style { fg = "#89bef1" }

local function children(path, depth)
  local entries, err = rex.fs.list(path)
  if not entries then return nil, err end
  local items = {}
  for _, entry in ipairs(entries) do
    if entry.kind == "file" or entry.kind == "directory" then
      items[#items + 1] = {
        path = path:gsub("/$", "") .. "/" .. entry.name,
        name = entry.name, directory = entry.kind == "directory", depth = depth,
      }
    end
  end
  table.sort(items, function(a, b)
    if a.directory ~= b.directory then return a.directory end
    return a.name < b.name
  end)
  return items
end

local function toggle(tree, node)
  local rows = tree.rows
  if node.expanded then
    while rows[tree.row + 1] and rows[tree.row + 1].depth > node.depth do
      table.remove(rows, tree.row + 1)
    end
  else
    local items, err = children(node.path, node.depth + 1)
    if not items then tree.error = err return end
    for i, item in ipairs(items) do table.insert(rows, tree.row + i, item) end
  end
  node.expanded = not node.expanded
end

-- Only split an editor belonging to this tree and still in its Rex tab.
local function open(self, file, key, send)
  local session = self.options.session_id
  local result, err = rex.call("session.list_blocks", { session_id = session })
  if not result then return nil, err end
  local tree_window
  for _, block in ipairs(result.blocks) do
    if block.block_id == self.id then tree_window = block.window_id end
  end
  local anchor = self.id
  for _, block in ipairs(result.blocks) do
    local id = block.block_id
    local view = self.cache.editor.views[id]
    if view and block.window_id then
      if key == "enter" and view.cache.path == file.path then
        return layout.focus(session, id)
      end
      if block.window_id == tree_window then anchor = id end
    end
  end
  local main = self.cache.editor.main
  if key == "enter" and main and (not main.cache.path or main.cache.path == "") then
    send(main, { path = file.path })
    return layout.focus(session, main.id)
  end
  return layout.open(session, self.options.editor_id, anchor, {
    path = file.path, primary = not main, kind = key == "t" and "tab" or "right",
    ratio = anchor == self.id and 0.23 or 0.5,
  })
end

local function load_folder(tree, path)
  local rows, err = children(path, 0)
  tree.error = err
  if rows then tree.rows, tree.root, tree.row, tree.first = rows, path, 1, 1 end
end

local function node_at(tree, at)
  if not at or type(at.y) ~= "number" or not tree.height or at.y < 0 or at.y >= tree.height then return end
  return tree.rows[tree.first + at.y]
end

local function destination(tree, at)
  local node = node_at(tree, at)
  if not node then return tree.root end
  if node.directory then return node.path end
  return node.path:match("^(.+)/[^/]+$") or "/"
end

local function reveal(tree, folder, path)
  local expanded = { [folder] = true }
  for _, node in ipairs(tree.rows) do
    if node.expanded then expanded[node.path] = true end
  end
  load_folder(tree, tree.root)
  if tree.error then return end
  local selected_row = 1
  local i = 1
  while i <= #tree.rows do
    local node = tree.rows[i]
    if node.directory and expanded[node.path] then
      tree.row = i
      toggle(tree, node)
    end
    if node.path == path then selected_row = i end
    i = i + 1
  end
  tree.row = selected_row
end

local function drop(self, items, at)
  local tree = self.cache
  tree.pressed = nil
  -- Resolve the row once: inserting the first file can shift the remaining
  -- targets in a multi-file drop.
  local folder = destination(tree, at) or self.options.root
  local files = {}
  for _, item in ipairs(items) do
    if item.kind == "file" then files[#files + 1] = item.path end
  end
  if #files == 0 then
    if items[1].kind == "directory" then load_folder(tree, items[1].path) end
    self:redraw()
    return
  end
  local result, err = rex.exec({ nvim, "--clean", "-i", "NONE", "-l", copy_script, folder, unpack(files) })
  if result and result.ok then
    local copied, decode_err = rex.json.decode(result.stdout)
    tree.error = decode_err
    if copied then
      if copied.first then reveal(tree, folder, copied.first) end
      tree.error = copied.error or tree.error
    end
  else
    tree.error = err or (result and result.stderr) or "Copy failed"
  end
  self:redraw()
end

local function move(tree, delta)
  tree.row = math.max(1, math.min(#tree.rows, tree.row + delta))
end

local function drag(self, args)
  local tree = self.cache
  local node = node_at(tree, args.at)
  if not node then return {} end
  tree.pressed = nil
  return { items = { {
    kind = node.directory and "directory" or "file", name = node.name, path = node.path,
  } } }
end

return function(editor_for, release, send, drop_method)
  local function activate(self, key)
    local tree = self.cache
    local node = tree.rows[tree.row]
    if not node then return end
    tree.error = nil
    if node.directory then
      if key == "enter" or key == "l" and not node.expanded or key == "h" and node.expanded then
        toggle(tree, node)
      end
    elseif key ~= "h" then
      local _, err = open(self, node, key == "l" and "enter" or key, send)
      tree.error = err
    end
  end

  rex.block_type {
    name = "dev.floatdrop.rex.nvim.tree",
    title = "rex.nvim files",
    options = {
      type = "object", required = { "root", "editor_id", "session_id" },
      properties = {
        root = { type = "string" },
        editor_id = { type = "string" },
        session_id = { type = "string" },
      },
    },
    create = function(self)
      local tree = self.cache
      tree.editor = editor_for(self.options.editor_id)
      tree.editor.tree = self
      tree.rows, tree.first, tree.row = {}, 1, 1
      load_folder(tree, self.options.root)
    end,
    close = function(self)
      local editor = self.cache.editor
      editor.tree = nil
      release(editor)
    end,
    methods = {
      drag = {
        args = { type = "object", properties = { at = { type = "object" } } },
        run = drag,
      },
      drop = drop_method(drop),
    },
    on = {
      mouse = function(self, ev)
        local tree = self.cache
        if ev.kind == "wheel" then
          move(tree, (ev.dy or 0) * 3)
          return
        end
        if ev.button ~= "left" then return end
        local row = tree.first + ev.y - 1
        if ev.kind == "press" and ev.y <= tree.height and tree.rows[row] then
          tree.row, tree.pressed = row, row
        elseif ev.kind == "release" then
          local pressed = tree.pressed
          tree.pressed = nil
          if pressed == row then activate(self, "enter") end
        elseif ev.kind == "move" then
          tree.pressed = nil
        end
      end,
    },
    key = function(self, ev)
      local tree, key = self.cache, ev.key
      if key == "j" or key == "down" then
        move(tree, 1)
      elseif key == "k" or key == "up" then
        move(tree, -1)
      elseif key == "r" then
        load_folder(tree, tree.root or self.options.root)
      elseif key == "enter" or key == "l" or key == "h" or key == "v" or key == "t" then
        activate(self, key)
      end
    end,
    draw = function(self, frame)
      local tree = self.cache
      tree.height = math.max(0, frame.height - 1)
      tree.first = math.max(1, math.min(tree.first, tree.row, #tree.rows - tree.height + 1), tree.row - tree.height + 1)
      for i = tree.first, math.min(#tree.rows, tree.first + tree.height - 1) do
        local node = tree.rows[i]
        local marker = node.directory and (node.expanded and "▾ " or "▸ ") or "  "
        local label = string.rep("  ", node.depth) .. marker .. node.name:gsub("%c", "?")
        if i == tree.row then label = selected(rex.text.pad(label, frame.width))
        elseif node.directory then label = folder(label) end
        frame:print(1, i - tree.first + 1, label)
      end
      frame:print(1, frame.height, tree.error or tree.editor.error or "↵ open  v split  t tab")
    end,
  }
end
