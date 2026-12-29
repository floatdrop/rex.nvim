local layout = require("rex_nvim.layout")
local plain = rex.tui.style {}
local default = setmetatable({ selected = rex.tui.style { reverse = true } }, { __index = function() return plain end })
local hint = "↵ go  h l fold  a all  ?"
local help = {
  "↵     go to the symbol", "l h   expand, collapse", "a     show all kinds, or the main ones",
  "esc   back to the editor", "q     close",
  "␣ ␣   find a file", "␣ /   search in the project",
}

-- The kinds that give a file its structure. Servers also report every field and
-- local variable. The other kinds are shown on request, or if there is nothing else.
local looks = {
  Function = { "ƒ", "callable" }, Method = { "ƒ", "callable" }, Constructor = { "ƒ", "callable" },
  Class = { "◇", "type" }, Struct = { "◇", "type" }, Interface = { "◇", "type" }, Enum = { "◇", "type" },
  Module = { "□", "directory" }, Namespace = { "□", "directory" }, Heading = { "#", "file" },
}
local other = { "·", "ignored" }

return function(plugin)
  local function request(self, message)
    plugin.send(self, { outline = message, global = true })
  end

  local function watch(self) request(self, { watch = true }) end

  local function build(self, select)
    local outline, rows, above, seen = self.cache, {}, {}, {}
    local all = true
    for _, symbol in ipairs(outline.symbols or {}) do
      if looks[symbol.kind] then all = self.state.all or false end
    end
    for _, symbol in ipairs(outline.symbols or {}) do
      for depth = #above, symbol.depth + 1, -1 do above[depth] = nil end
      local parent = above[#above] or { key = "" }
      local entry = parent
      if all or looks[symbol.kind] then
        if parent.row then parent.row.parent = true end
        local key = parent.key .. "\n" .. symbol.name
        seen[key] = (seen[key] or 0) + 1
        if seen[key] > 1 then key = key .. "\n" .. seen[key] end
        entry = { key = key, folded = parent.folded or outline.folded[key] }
        if not parent.folded then
          entry.row = { symbol = symbol, key = key, up = parent.key, depth = parent.row and parent.row.depth + 1 or 0 }
          rows[#rows + 1] = entry.row
        else
          entry.row = parent.row
        end
      end
      above[symbol.depth + 1] = entry
    end
    outline.rows, outline.row = rows, math.max(1, math.min(outline.row, #rows))
    -- What contains it, if it is not visible any more.
    for i, row in ipairs(rows) do
      if select and (select .. "\n"):sub(1, #row.key + 1) == row.key .. "\n" then outline.row = i end
    end
    self:redraw()
  end

  -- Select the innermost symbol around the editor's cursor, or the last before it.
  local function follow(self, force)
    local outline, at = self.cache, self.cache.editor.position
    if not at or at.buffer ~= outline.buffer then return end
    if not force and outline.followed == at.line then return end
    local found, around
    for i, row in ipairs(outline.rows) do
      if row.symbol.first > at.line then break end
      if row.symbol.last >= at.line then around = i end
      found = i
    end
    outline.followed, outline.row = at.line, around or found or 1
    self:redraw()
  end

  local function receive(self, message)
    local outline = self.cache
    if message.buffer ~= outline.buffer then outline.folded, outline.first = {}, 1 end
    outline.buffer, outline.symbols = message.buffer, message.symbols or {}
    build(self)
    follow(self, true)
  end

  local function editor_pane(self)
    local editor = self.cache.editor
    local view = editor.active and editor.views[editor.active] or select(2, next(editor.views))
    if view then return layout.focus(self.options.session_id, view.id) end
  end

  local function go(self)
    local outline = self.cache
    local row = outline.rows[outline.row]
    if not row then return end
    request(self, { go = { buffer = outline.buffer, line = row.symbol.line, col = row.symbol.col } })
    editor_pane(self)
  end

  local function move(self, delta)
    local outline = self.cache
    outline.row = math.max(1, math.min(#outline.rows, outline.row + delta))
  end

  local actions = {}
  function actions.j(self) move(self, 1) end
  function actions.k(self) move(self, -1) end
  actions.down, actions.up, actions.enter = actions.j, actions.k, go
  actions["?"] = function(self) self.cache.help = true end
  actions.esc = editor_pane

  function actions.q(self)
    editor_pane(self)
    self:close()
  end

  function actions.a(self, row)
    self.state.all = not self.state.all
    build(self, row and row.key)
  end

  function actions.l(self, row)
    if not row or not self.cache.folded[row.key] then return end
    self.cache.folded[row.key] = nil
    build(self, row.key)
  end

  function actions.h(self, row)
    if not row then return end
    if row.parent and not self.cache.folded[row.key] then
      self.cache.folded[row.key] = true
      return build(self, row.key)
    end
    for i, candidate in ipairs(self.cache.rows) do
      if candidate.key == row.up then self.cache.row = i end
    end
  end

  -- Keep incomplete leader sequences here. Never send literal keys to
  -- Neovim, which may still be editing text in another pane.
  local function shortcut(self, event)
    local outline = self.cache
    local keys = outline.editor.shortcuts
    if not keys then return end
    local key = event.key == "space" and " " or event.key
    local now = rex.time.monotonic()
    local prefix = outline.prefix and now < outline.deadline and outline.prefix or ""
    outline.prefix = nil
    local chord = prefix .. key
    if keys[chord] == nil then return prefix ~= "" end
    if keys[chord] then
      local _, err = plugin.project(self, { shortcut = chord })
      if err then rex.log("warn", "rex.nvim: " .. tostring(err)) end
    else
      outline.prefix, outline.deadline = chord, now + 1
    end
    return true
  end

  rex.block_type {
    name = "dev.floatdrop.rex.nvim.outline",
    title = "rex.nvim outline",
    options = {
      type = "object", required = { "editor_id", "session_id" },
      properties = { root = { type = "string" }, editor_id = { type = "string" }, session_id = { type = "string" } },
    },
    create = function(self)
      local outline = self.cache
      outline.editor = plugin.editor_for(self.options.editor_id)
      outline.editor.outline = self
      outline.rows, outline.folded, outline.first, outline.row = {}, {}, 1, 1
      outline.receive, outline.follow, outline.watch = receive, follow, watch
      self:set_title("\238\173\155 Outline") -- U+EB5B, the symbol of a class
      watch(self)
    end,
    close = function(self)
      -- Another outline may have taken its place already.
      if self.cache.editor.outline ~= self then return end
      request(self, { watch = false })
      self.cache.editor.outline = nil
    end,
    methods = {
      state = {
        description = "Visible symbols with their kind, depth and line, and the number of the selected one.",
        run = function(self)
          local rows = rex.json.array({})
          for i, row in ipairs(self.cache.rows) do
            rows[i] = { name = row.symbol.name, kind = row.symbol.kind, depth = row.depth, line = row.symbol.line }
          end
          return { rows = rows, selected = self.cache.row, buffer = self.cache.buffer }
        end,
      },
    },
    on = {
      mouse = function(self, event)
        local outline = self.cache
        outline.prefix = nil
        if event.kind == "wheel" then return move(self, (event.dy or 0) * 3) end
        if event.button ~= "left" or event.kind == "move" then return end
        local row = event.y <= (outline.height or 0) and outline.rows[outline.first + event.y - 1]
        if event.kind == "press" then
          outline.pressed, outline.help = row, nil
          if row then outline.row = outline.first + event.y - 1 end
        elseif row and row == outline.pressed then
          outline.pressed = nil
          go(self)
        end
      end,
    },
    key = function(self, event)
      local outline = self.cache
      outline.help = nil
      if shortcut(self, event) then return end
      local key = event.text and event.text ~= "" and event.text or event.key
      local action = actions[key] or actions[event.key]
      if action then action(self, outline.rows[outline.row]) end
    end,
    draw = function(self, frame)
      local outline, theme, width = self.cache, self.cache.editor.theme or default, frame.width
      outline.height = math.max(0, frame.height - 1)
      outline.first = math.max(1, math.min(outline.first, outline.row, #outline.rows - outline.height + 1),
        outline.row - outline.height + 1)
      for line = 1, outline.height do
        local row, text, style = outline.rows[outline.first + line - 1], "", theme.file
        if outline.help then
          text = help[line] and " " .. help[line] or ""
        elseif row then
          local look = looks[row.symbol.kind] or other
          local marker = row.parent and (outline.folded[row.key] and "▸ " or "▾ ") or "  "
          text = " " .. ("  "):rep(row.depth) .. marker .. look[1] .. " " .. row.symbol.name:gsub("%c", "?")
          style = outline.first + line - 1 == outline.row and theme.selected or theme[look[2]]
        elseif line == 1 and outline.symbols then
          text, style = " No symbols in this file", theme.ignored
        end
        frame:print(1, line, style(rex.text.pad(rex.text.truncate(text, width), width)))
      end
      frame:print(1, frame.height, theme.status(rex.text.pad(rex.text.truncate(" " .. hint, width), width)))
    end,
  }
end
