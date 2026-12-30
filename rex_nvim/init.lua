-- Loaded by Rex as a block plugin. Blocks can be restored in any order after a
-- plugin reload, and keep what is in self.state.
local layout = require("rex_nvim.layout")
local editors = {}
local driver = rex.fs.script_dir() .. "/ui.lua"
local nvim = os.getenv("REX_NVIM_BINARY") or "nvim"

local function editor_for(id)
  if not editors[id] then editors[id] = { views = {}, pending = {} } end
  return editors[id]
end

-- The bridge goes away with the last pane. Neovim itself keeps running.
local function release(editor)
  if editor.tree or editor.outline or next(editor.views) then return end
  editor.stopped = true
  if editor.process then editor.process:close_stdin() end
end

local function tell(editor, message)
  local line = assert(rex.json.encode(message)) .. "\n"
  if editor.pending then
    table.insert(editor.pending, line)
  elseif editor.process and not editor.stopped then
    return editor.process:write(line)
  end
  return true
end

local function send(block, message)
  message.id = block.id
  local ok, err = tell(block.cache.editor, message)
  if not ok then block.cache.error = err end
end

local function attach(view)
  local options, state = view.options, view.state
  send(view, {
    attach = true, sidebar = view.cache.sidebar,
    path = state.path or options.path, cursor = state.cursor or options.cursor,
    pid = options.pid, buffer = not state.path and options.buffer or nil, window = options.window,
    token = options.token, layer = options.token ~= nil or nil, stay = options.stay, share = options.share,
    width = view.cache.width, height = view.cache.height,
  })
end

local function redraw(editor)
  if editor.tree then editor.tree:redraw() end
  if editor.outline then editor.outline:redraw() end
  for _, view in pairs(editor.views) do view:redraw() end
end

-- Numbers from 16 up are shades and tints of a dark theme: 232 to 255 go from
-- its background to its text, the others mix red, green and blue in six steps.
-- A light theme needs their counterparts. Rex picks one, and draws it.
local function for_both(color)
  if type(color) ~= "number" or color < 16 then return color end
  if color >= 232 then return { dark = color, light = 487 - color } end
  -- Text would be hard to read on the exact counterparts of these two, which
  -- mark changed words. These are the ones of the changed lines, 22 and 52.
  if color == 28 then return { dark = color, light = 194 } end
  if color == 88 then return { dark = color, light = 224 } end
  local r, g, b = math.floor((color - 16) / 36), math.floor((color - 16) / 6) % 6, (color - 16) % 6
  local most = math.max(r, g, b)
  local add = 5 - most
  if r == g and g == b then return { dark = color, light = 231 - (color - 16) } end
  return { dark = color, light = 16 + 36 * (r + add) + 6 * (g + add) + b + add }
end

local function style(spec)
  spec.fg, spec.bg = for_both(spec.fg), for_both(spec.bg)
  return rex.tui.style(spec)
end

local function show(view, frame)
  local state = frame.state
  if state and view.cache.sidebar then
    state.root = view.options.root
  elseif state and not state.layer then
    if state.path ~= view.state.path then view.state.path = state.path end
    local title = (state.icon and state.icon .. " " or "") .. (state.label or state.path:match("[^/]+$") or "Untitled")
    if title ~= view.cache.title then
      view.cache.title = title
      view:set_title(title)
    end
    view.state.cursor = state.cursor
    if state.active then view.cache.editor.active = view.id end
  end
  for key, spec in pairs(frame.styles or {}) do frame.styles[key] = style(spec) end
  view.cache.frame = frame
  view:redraw()
end

local function pane(editor, id)
  for _, sidebar in pairs({ editor.tree, editor.outline }) do
    if sidebar.id == id then return sidebar end
  end
  return editor.views[id]
end

-- A picker or file opened from a sidebar belongs to a file pane in its tab.
local function project(sidebar, request)
  local session = sidebar.cache.editor.session
  local target, err = layout.target(sidebar)
  if err then return nil, err end
  if target and not request.kind then
    local ok, why = layout.focus(session, target.id)
    if ok then send(target, request) end
    return ok, why
  end
  -- A project tab can be down to just the tree after :q.
  if not target then request.ratio = layout.side end
  return layout.open(session, sidebar.options.editor_id, target and target.id or sidebar.id, request)
end

local function receive(editor, line)
  local frame = rex.json.decode(line)
  if not frame then return end
  if frame.progress or frame.notice then
    editor.progress, editor.notice = frame.progress, frame.notice or editor.notice
    return redraw(editor)
  end
  local view = pane(editor, frame.id)
  if not view then return end
  if frame.project then
    view:after(0, function()
      local _, err = project(view, frame.project)
      if err then send(view, { error = tostring(err) }) end
    end)
  elseif frame.close then
    if view.cache.sidebar or not editor.shell then return view:close() end
    view:after(0, function()
      layout.restore(editor, view.id)
      view:close()
    end)
  elseif frame.copy then
    view:copy(frame.copy)
  elseif frame.resize then
    view:after(0, function() layout.resize(editor.session, view.id, frame.resize) end)
  elseif frame.focus then
    -- Follow a closing split to its neighbor, but don't jump to an unrelated
    -- editor when the last view in the shell's place closes.
    if not frame.after_close or editor.focus_layer and editor.focus_layer == view.cache.layer then
      view:after(0, function() layout.focus(editor.session, view.id) end)
    end
  elseif frame.layout and frame.layout.share and not editor.focus_layer then
    -- A popup that opens late must not take the focus from another tab or pane.
    send(view, { stays = true })
  elseif frame.layout then
    view:after(0, function()
      local _, err = layout.from_view(view, frame.layout)
      if err then send(view, { error = tostring(err), token = frame.layout.token }) end
    end)
  else
    show(view, frame)
  end
end

local function print_text(frame, text)
  local row, width = 1, math.max(frame.width, 1)
  for line in (text .. "\n"):gmatch("(.-)\n") do
    repeat
      local part = line
      if #line > width then
        part = line:sub(1, width):match("^(.*%S)%s") or line:sub(1, width)
      end
      if row <= frame.height then frame:print(1, row, part) end
      line, row = line:sub(#part + 1):gsub("^%s+", ""), row + 1
    until line == ""
  end
end

local function run(editor, options)
  local partial = ""
  local proc, err = rex.exec.start({
    nvim, "--clean", "-i", "NONE", "-l", driver, options.root,
    options.review and "review" or options.clean and "clean" or "project",
    options.session_id, editor.id, options.review,
  }, {
    cwd = options.root,
    env = { PATH = rex.exec.login_path() },
    stdin = true,
    -- Preview.4 defaults to 30 seconds and requires a positive timeout.
    -- Normally the process exits on EOF when the last visible block closes.
    timeout = 365 * 24 * 60 * 60,
    stdout = function(chunk)
      local data, pos = partial .. chunk, 1
      while true do
        local newline = data:find("\n", pos, true)
        if not newline then break end
        receive(editor, data:sub(pos, newline - 1))
        pos = newline + 1
      end
      partial = data:sub(pos)
    end,
  })
  if not proc then return false, err end
  editor.process = proc
  if #editor.pending > 0 then proc:write(table.concat(editor.pending)) end
  editor.pending = nil
  if editor.stopped then proc:close_stdin() end
  local result, reason = proc:wait()
  editor.process = nil
  if result and result.ok then return true end
  return false, reason or result.stderr ~= "" and result.stderr or "Neovim stopped unexpectedly"
end

-- Returns after :qa or when the last pane closes. A crashed editor is started
-- again with the same panes, and recovers unsaved text from its swap files.
local function supervise(editor, options)
  local failures = 0
  while true do
    local started = rex.time.monotonic()
    local quit, err = run(editor, options)
    if quit or editor.stopped then return end
    failures = rex.time.monotonic() - started < 5 and failures + 1 or 1
    editor.pending = {}
    if failures > 3 then return err end
    if editor.tree then attach(editor.tree) end
    if editor.outline then attach(editor.outline) end
    for _, view in pairs(editor.views) do attach(view) end
  end
end

-- Waiting inside a callback serializes other callbacks on the same block.
-- Give the process a detached block so that the tree and views stay responsive.
rex.block_type {
  name = "dev.floatdrop.rex.nvim.editor",
  title = "rex.nvim connection",
  options = {
    type = "object", required = { "root", "session_id" },
    properties = {
      root = { type = "string" }, session_id = { type = "string" }, clean = { type = "boolean" },
      shell = { type = "object" },
      review = { type = "string" }, -- JSON, see review.lua
    },
  },
  create = function(self)
    local editor = editor_for(self.id)
    editor.id, editor.session, editor.root = self.id, self.options.session_id, self.options.root
    editor.review, editor.shell, editor.state = self.options.review, self.options.shell, self.state
    editor.clean = self.options.clean == true
    self:after(0, function()
      editor.error = supervise(editor, self.options)
      if editor.error then return redraw(editor) end
      layout.restore(editor)
      for _, view in pairs(editor.views) do view:close() end
      if editor.tree then editor.tree:close() end
      if editor.outline then editor.outline:close() end
      self:close()
    end)
  end,
  close = function(self)
    editors[self.id] = nil
  end,
  draw = function(self, frame)
    frame:print(1, 1, "rex.nvim")
  end,
}

local view_type = {
  name = "dev.floatdrop.rex.nvim.view",
  title = "rex.nvim",
  options = {
    type = "object", required = { "editor_id" },
    properties = {
      editor_id = { type = "string" }, path = { type = "string" }, cursor = { type = "array" },
      buffer = { type = "integer" }, window = { type = "integer" }, pid = { type = "integer" },
      token = { type = "integer" }, title = { type = "string" }, shortcut = { type = "string" },
      stay = { type = "boolean" }, -- leave the focus where it is
      share = { type = "array" }, -- of the screen that a popup takes up, see ui.lua
    },
  },
  methods = {
    open = {
      description = "Go to a pane that shows this project, and open the file at path in it if given. "
        .. "Returns nothing if this is another project or no pane shows it. With review, the same for a review.",
      args = {
        type = "object", required = { "root" },
        properties = {
          root = { type = "string" }, path = { type = "string" }, review = { type = "string" }, clean = { type = "boolean" },
        },
      },
      run = function(self, args)
        local editor = self.cache.editor
        if editor.root ~= args.root or not editor.review ~= not args.review then return {} end
        if args.clean ~= nil and args.clean ~= editor.clean then return {} end
        local panes = {}
        for _, view in pairs(editor.views) do
          if not view.options.token then table.insert(panes, view.id == editor.active and 1 or #panes + 1, view) end
        end
        for _, view in ipairs(panes) do
          -- This fails for a pane that was closed and is only kept for undo.
          if layout.focus(editor.session, view.id) then
            if args.path then send(view, { path = args.path }) end
            if args.review then send(view, { review = args.review }) end
            return { view = view.id, review = editor.review, tree = editor.tree and editor.tree.id,
              root = editor.root, editor = self.options.editor_id }
          end
        end
        return {}
      end,
    },
    state = {
      description = "Neovim window, buffer and grid displayed by this Rex block.",
      run = function(self)
        local data = self.cache.frame
        return data and data.state or {}
      end,
    },
  },
  create = function(self)
    local editor = editor_for(self.options.editor_id)
    editor.views[self.id] = self
    self.cache.editor = editor
    if self.options.token then editor.opening, self.cache.opened = self, rex.time.monotonic() end
    if self.options.title then self:set_title(self.options.title) end
    attach(self)
    if self.options.shortcut and not self.state.started then
      self.state.started = true
      send(self, { shortcut = self.options.shortcut })
    end
  end,
  close = function(self)
    local editor = self.cache.editor
    if editor[self.cache.sidebar] == self then editor[self.cache.sidebar] = nil end
    editor.views[self.id] = nil
    if editor.opening == self then editor.opening = nil end
    send(self, { close = true })
    release(editor)
  end,
  key = function(self, event)
    local editor = self.cache.editor
    if editor.notice then
      editor.notice = nil
      return redraw(editor)
    end
    send(self, { key = event.key, text = event.text })
  end,
  on = {
    mouse = function(self, event) send(self, { mouse = event }) end,
    paste = function(self, event) send(self, { paste = event.text }) end,
  },
  draw = function(self, frame)
    local cache = self.cache
    if cache.width ~= frame.width or cache.height ~= frame.height then
      cache.width, cache.height = frame.width, frame.height
      self:after(0, function()
        send(self, { width = cache.width, height = cache.height })
      end)
    end
    local data, err = cache.frame, cache.error or cache.editor.error
    if err or data and data.error then return print_text(frame, err or data.error) end
    if cache.editor.notice then return print_text(frame, cache.editor.notice) end
    if not data then
      return print_text(frame, cache.editor.progress or "Starting Neovim…\nThe first start downloads its plugins.")
    end
    for row, runs in ipairs(data.lines) do
      if row > frame.height then break end
      for _, run in ipairs(runs) do
        frame:print(run[1], row, data.styles[run[3]](run[2]))
      end
    end
    if data.cursor then
      local x, y, char = unpack(data.cursor)
      frame:print(x, y, data.styles.cursor(char))
    end
  end,
}

rex.block_type(view_type)

-- The sidebars are external Neovim windows like a file pane. Keep their Rex
-- identity distinct so they never count as an open file when returning to a shell.
for kind, title in pairs({ tree = "\243\176\137\139 %s", outline = "\238\173\155 Outline" }) do
  rex.block_type {
    name = "dev.floatdrop.rex.nvim." .. kind,
    title = "rex.nvim " .. kind,
    options = {
      type = "object", required = { "root", "editor_id", "session_id" },
      properties = { root = { type = "string" }, editor_id = { type = "string" }, session_id = { type = "string" } },
    },
    create = function(self)
      local editor = editor_for(self.options.editor_id)
      self.cache.editor, self.cache.sidebar, editor[kind] = editor, kind, self
      self:set_title(title:format(self.options.root:match("[^/]+$") or "/"))
      attach(self)
    end,
    methods = { state = view_type.methods.state },
    close = view_type.close, key = view_type.key, on = view_type.on, draw = view_type.draw,
  }
end

-- Rex keeps a closed pane for undo without telling it. It is in no window then.
local function track(editor, placed, focused)
  local layers = {}
  for id, view in pairs(editor.views) do
    view.cache.layer = placed[id]
    if placed[id] then layers[placed[id]] = true end
  end
  local visible = next(layers) ~= nil
  if not editor.shell then
    -- A project tab can stay open with just a tree, but not just an outline.
    if editor.tree and placed[editor.tree.id] then visible = true end
    if editor.visible and not visible and editor.outline and placed[editor.outline.id] then editor.outline:close() end
  elseif editor.visible then
    -- Restore before removing the sidebars, even if :tabedit left a view in another tab.
    if not layers[editor.shell.layer_id] then layout.restore(editor) end
    for _, pane in pairs({ editor.tree, editor.outline }) do
      local layer = placed[pane.id]
      if layer and not layers[layer] then pane:close() end
    end
  end
  local ours = pane(editor, focused)
  editor.focus_layer = ours and placed[focused]
  if visible ~= (editor.visible or false) then tell(editor, { hidden = not visible, global = true }) end
  editor.visible = visible
end

-- While a floating pane opens, Rex can still report the one below as focused.
-- Going there would close the popup, so ignore that for a second, unless the
-- new pane is gone again. Keys and clicks go to their pane at once.
local function covered(editor, placed, view)
  local layer = editor.opening
  if not layer or rex.time.monotonic() - layer.cache.opened > 1 then return false end
  if layer.cache.placed and not placed[layer.id] then
    editor.opening = nil
    return false
  end
  layer.cache.placed = placed[layer.id]
  return layer ~= view
end

rex.on("session_view_changed", function(ctx)
  local snapshot, placed, focused
  for _, editor in pairs(editors) do
    if editor.session == ctx.session_id and (editor.tree or next(editor.views) or editor.shell) then
      if not snapshot then
        snapshot, placed = rex.call("session.view", { session_id = ctx.session_id }), {}
        if not snapshot then return end
        for _, window in ipairs(snapshot.windows or {}) do
          if window.window_id == snapshot.active_window_id then focused = window.focused_block_id end
          for _, layer in ipairs(window.layers) do
            for _, block in ipairs(layer.blocks or {}) do placed[block.block_id] = layer.layer_id end
          end
        end
      end
      track(editor, placed, focused)
      local view = pane(editor, focused)
      local skip = covered(editor, placed, view)
      if view and not skip then send(view, { focus = true }) end
    end
  end
end)
