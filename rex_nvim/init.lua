-- Loaded by Rex. Blocks can be restored in any order after a plugin reload.
local layout = require("rex_nvim.layout")
local editors = {}
local driver = rex.fs.script_dir() .. "/ui.lua"
local nvim = os.getenv("REX_NVIM_BINARY") or "nvim"
local cursor = rex.tui.style { fg = "#111820", bg = "#a3e6d3" }
local status = rex.tui.style { fg = "#a3e6d3", bold = true }

local function editor_for(id)
  if not editors[id] then editors[id] = { views = {}, pending = {} } end
  return editors[id]
end

local function release(editor)
  if editor.tree or next(editor.views) then return end
  editor.stopped = true
  if editor.process then editor.process:close_stdin() end
end

local function send(view, message)
  local editor = view.cache.editor
  message.id = view.id
  local line = assert(rex.json.encode(message)) .. "\n"
  if editor.pending then
    table.insert(editor.pending, line)
  elseif editor.process and not editor.stopped then
    local ok, err = editor.process:write(line)
    if not ok then view.cache.error = err end
  end
end

local function receive(editor, line)
  local frame = rex.json.decode(line)
  local view = frame and editor.views[frame.id]
  if not view then return end
  if frame.close then
    view:close()
    return
  end
  if frame.layout then
    view:after(0, function()
      local _, err = layout.from_view(view, frame.layout)
      if err then send(view, { error = err }) end
    end)
    return
  end
  if frame.path and frame.path ~= view.cache.path then
    view.cache.path = frame.path
    view:set_title(frame.path:match("[^/]+$") or (frame.state.lazyvim and "LazyVim" or "Neovim"))
  end
  if frame.styles then
    for key, spec in pairs(frame.styles) do frame.styles[key] = rex.tui.style(spec) end
  end
  view.cache.frame = frame
  view:redraw()
end

local function run(editor, options)
  local partial = ""
  local proc, err = rex.exec.start({
    nvim, "--clean", "-i", "NONE", "-l", driver, options.clean and "clean" or "user",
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
  if not proc then return err end
  editor.process = proc
  if #editor.pending > 0 then proc:write(table.concat(editor.pending)) end
  editor.pending = nil
  if editor.stopped then proc:close_stdin() end
  local result, reason = proc:wait()
  editor.process = nil
  if not result then return reason end
  if not result.ok and not editor.stopped then return result.stderr ~= "" and result.stderr or "Neovim exited" end
end

-- Waiting inside a callback serializes other callbacks on the same block.
-- Give the process a detached block so that the tree and views stay responsive.
rex.block_type {
  name = "dev.floatdrop.rex.nvim.editor",
  title = "rex.nvim process",
  options = {
    type = "object", required = { "root", "session_id" },
    properties = {
      root = { type = "string" }, session_id = { type = "string" }, clean = { type = "boolean" },
    },
  },
  create = function(self)
    local editor = editor_for(self.id)
    editor.session, editor.root = self.options.session_id, self.options.root
    self:after(0, function()
      editor.error = run(editor, self.options)
      editor.pending = nil
      if editor.error then
        if editor.tree then editor.tree:redraw() end
        for _, view in pairs(editor.views) do view:redraw() end
      else
        for _, view in pairs(editor.views) do view:close() end
        if editor.tree then editor.tree:close() end
      end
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

local function drop_method(handler)
  return {
    args = {
      type = "object", properties = { at = { type = "object" }, items = { type = "array" } },
      required = { "items" },
    },
    run = function(self, args)
      local items = {}
      for _, item in ipairs(args.items) do
        if item.kind == "data" and item.data and item.mime == "text/plain" then
          items[#items + 1] = item
        elseif item.path and item.path:sub(1, 1) == "/" then
          -- Rex supplies a local path only for items on the same host.
          local info = rex.fs.stat(item.path)
          if info and (info.kind == "file" or info.kind == "directory") then
            items[#items + 1] = { kind = info.kind, path = item.path }
          end
        end
      end
      if #items > 0 then handler(self, items, args.at) end
      return {}
    end,
  }
end

rex.block_type {
  name = "dev.floatdrop.rex.nvim.view",
  title = "rex.nvim",
  options = {
    type = "object", required = { "editor_id" },
    properties = {
      editor_id = { type = "string" }, path = { type = "string" },
      primary = { type = "boolean" }, buffer = { type = "integer" },
    },
  },
  methods = {
    drop = drop_method(function(self, items, at)
      for _, item in ipairs(items) do
        if item.kind == "file" then
          send(self, { path = item.path, at = at })
        elseif item.kind == "data" then
          send(self, { data = item.data, at = at })
        end
      end
      layout.focus(self.cache.editor.session, self.id)
    end),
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
    if self.options.primary then editor.main = self end
    send(self, {
      attach = true, primary = self.options.primary, path = self.options.path, buffer = self.options.buffer,
    })
  end,
  close = function(self)
    local editor = self.cache.editor
    editor.views[self.id] = nil
    if editor.main == self then editor.main = nil end
    send(self, { close = true })
    release(editor)
  end,
  key = function(self, event)
    send(self, { key = event.key, text = event.text })
  end,
  on = {
    mouse = function(self, event) send(self, { mouse = event }) end,
    paste = function(self, event) send(self, { paste = event.text }) end,
  },
  draw = function(self, frame)
    local cache = self.cache
    if cache.error or cache.editor.error then
      frame:print(1, 1, cache.error or cache.editor.error)
      return
    end
    if cache.width ~= frame.width or cache.height ~= frame.height then
      cache.width, cache.height = frame.width, frame.height
      self:after(0, function()
        send(self, { width = cache.width, height = cache.height })
      end)
    end
    local data = cache.frame
    if not data then
      frame:print(1, 1, "Starting Neovim…")
      return
    end
    if data.error then
      frame:print(1, 1, data.error)
      return
    end
    for row, runs in ipairs(data.lines) do
      if row > frame.height then break end
      for _, run in ipairs(runs) do
        frame:print(run[1], row, data.styles[run[3]](run[2]))
      end
    end
    if data.cursor then
      local x, y, char = unpack(data.cursor)
      frame:print(x, y, cursor(char))
    end
    if data.status then frame:print(1, frame.height, status(data.status)) end
  end,
}

rex.on("session_view_changed", function(ctx)
  local snapshot
  for _, editor in pairs(editors) do
    if editor.session == ctx.session_id and next(editor.views) then
      snapshot = snapshot or rex.call("session.view", { session_id = ctx.session_id })
      if not snapshot then return end
      for _, window in ipairs(snapshot.windows) do
        local view = editor.views[window.focused_block_id]
        if window.window_id == snapshot.active_window_id and view then
          send(view, { focus = true })
          return
        end
      end
    end
  end
end)

require("rex_nvim.tree")(editor_for, release, send, drop_method)
