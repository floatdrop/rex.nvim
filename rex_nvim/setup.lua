-- In Rex's init.lua: require("rex_nvim")()
-- Options: nvim = "/absolute/path/to/nvim", rex = "/absolute/path/to/rex",
-- keys = false to leave Rex's own shortcuts alone.
local dir = rex.fs.script_dir()

local function find_nvim()
  for _, path in ipairs({
    "/opt/homebrew/bin/nvim", "/usr/local/bin/nvim", rex.fs.home_dir() .. "/.local/bin/nvim",
    "/usr/bin/nvim", "/snap/bin/nvim", "/run/current-system/sw/bin/nvim",
  }) do
    if rex.fs.exists(path) then return path end
  end
  error("rex.nvim: Neovim not found. Pass its path: require('rex_nvim') { nvim = '/path/to/nvim' }", 0)
end

-- Changes with the source files. Rex restarts a plugin whose command changed,
-- so "rex config reload" is enough after an update.
local function version()
  local newest, size = 0, 0
  for _, entry in ipairs(rex.fs.list(dir) or {}) do
    local info = entry.kind == "file" and rex.fs.stat(dir .. "/" .. entry.name)
    if info then newest, size = math.max(newest, info.mtime), size + info.size end
  end
  return ("%d-%d"):format(newest, size)
end

-- Where the program in the focused pane is. "pwd" would only know what a shell
-- has reported, and most shells report nothing.
local function pane_directory(ctx)
  if not ctx.block_id then return end
  local result = rex.call("block.method", {
    session_id = ctx.session_id, block_id = ctx.block_id, method = "process",
  })
  result = result and (result.result or result)
  if type(result) ~= "table" then return end
  local processes = { result.foreground }
  for _, process in ipairs(result.ancestors or {}) do processes[#processes + 1] = process end
  for _, process in ipairs(processes) do
    if type(process) == "table" and process.cwd then return process.cwd end
  end
end

-- The nearest folder with a .git, or the folder itself.
local function project(path)
  local folder = path
  while folder and folder ~= "" do
    if rex.fs.exists(folder .. "/.git") then return folder end
    folder = folder:match("^(.+)/[^/]+$")
  end
  return path
end

-- The absolute path of a file or folder. The last part need not exist yet.
local function resolve(ctx, path)
  if path:sub(1, 1) ~= "/" then path = (pane_directory(ctx) or rex.fs.home_dir()) .. "/" .. path end
  local real = rex.fs.realpath(path)
  if real then return real end
  local folder, name = path:match("^(.*)/([^/]+)$")
  folder = folder and rex.fs.realpath(folder == "" and "/" or folder)
  if not folder then error("No such folder: " .. path, 0) end
  return (folder == "/" and "" or folder) .. "/" .. name
end

-- The app that shows the calling pane, and the tab that a pane is in.
local function app_of(ctx, view)
  local app, window
  local result = rex.call("session.list_blocks", { session_id = ctx.session_id })
  for _, block in ipairs(result and result.blocks or {}) do
    if block.block_id == ctx.block_id then app = block.owner end
    if block.block_id == view then window = block.window_id end
  end
  return app, window
end

-- An app stays on its tab when something else changes the active one, such as
-- "rex do" in a shell or this plugin.
local function switch_app(ctx, view)
  local app, window = app_of(ctx, view)
  if not app or not window then return end
  local args = { session_id = ctx.session_id, window_id = window }
  -- The app that runs this action cannot answer before the action ends.
  if app == ctx.client_id then return rex.client.queue("session.select", args) end
  local ok, err = rex.client.perform {
    client_id = app, action = "session.select", args = args, session_id = ctx.session_id, timeout_ms = 2000,
  }
  if not ok then rex.log("warn", "rex.nvim: the app did not switch to the project: " .. tostring(err)) end
end

-- Go to the tab that already shows the project in this session, if there is one.
local function reopen(ctx, root, file)
  local result = rex.call("session.list_blocks", { session_id = ctx.session_id })
  for _, block in ipairs(result and result.blocks or {}) do
    if block.flavor == "dev.floatdrop.rex.nvim.view" then
      local shown = rex.call("block.method", {
        session_id = ctx.session_id, block_id = block.block_id, method = "open", args = { root = root, path = file },
      })
      shown = shown and (shown.result or shown)
      if type(shown) == "table" and shown.view then return shown end
    end
  end
end

-- Shortcuts of the Rex app that an editor needs, with what they do elsewhere.
local shared_keys = {
  ["cmd+p"] = { action = "pane.go_to", code = "key_p", char = "p" },
  ["cmd+/"] = { action = "client.sidebar.toggle", code = "slash", char = "/" },
}

local function in_editor(ctx)
  local result = ctx.block_id and rex.call("session.list_blocks", { session_id = ctx.session_id })
  for _, block in ipairs(result and result.blocks or {}) do
    if block.block_id == ctx.block_id then return block.flavor == "dev.floatdrop.rex.nvim.view" end
  end
  return false
end

local function share_keys()
  rex.action {
    name = "editor_key",
    title = "Press a Key in rex.nvim",
    description = "Sends the key to the editor if one is focused, and performs the app's action otherwise.",
    category = "rex.nvim",
    args = { key = "string" },
    run = function(ctx, args)
      local key = shared_keys[args.key] or error("Not a shared key: " .. args.key, 0)
      -- Queued, because waiting for the app's answer could hold up the key.
      if not in_editor(ctx) then return rex.client.queue(key.action) end
      local ok, err = rex.block(ctx.block_id):event {
        type = "key", key = key.code, mods = "super", consumed_mods = "", text = "",
        unshifted_codepoint = key.char:byte(), composing = false, action = "press",
      }
      if not ok then error(err, 0) end
    end,
  }
  for key in pairs(shared_keys) do rex.bind(key, "editor_key", { key = key }) end
end

return function(options)
  options = options or {}
  if options.keys ~= false then share_keys() end
  rex.plugin {
    name = "rex.nvim",
    command = { options.nvim or find_nvim(), "--clean", "-i", "NONE", "-l", dir .. "/host.lua", version(), options.rex },
  }

  local function open(ctx, args)
    local path, file = args.root, nil
    if args.path then
      local target = resolve(ctx, args.path)
      local found = rex.fs.stat(target)
      if not found or found.kind ~= "directory" then
        file, target = target, target:match("^(.+)/[^/]+$") or "/"
      end
      path = path or project(target)
    end
    if not path then
      path = pane_directory(ctx)
      path = path and project(path) or rex.fs.home_dir()
    end
    local root = rex.fs.realpath(path)
    local info = root and rex.fs.stat(root)
    if not info or info.kind ~= "directory" then error("Not a directory: " .. path, 0) end

    local shown = reopen(ctx, root, file)
    if shown then
      switch_app(ctx, shown.view)
      return shown
    end

    local flavor = "dev.floatdrop.rex.nvim."
    local editor, err = rex.session.new_block {
      flavor = flavor .. "editor",
      options = { root = root, session_id = ctx.session_id, clean = args.clean == true },
    }
    if not editor then error(err, 0) end
    local window
    window, err = rex.session.new_window {
      window_label = root:match("[^/]+$") or "/",
      layout = rex.layout.horizontal(0.2,
        rex.layout.block {
          flavor = flavor .. "tree",
          options = { root = root, session_id = ctx.session_id, editor_id = editor.block_id },
        },
        rex.layout.block { flavor = flavor .. "view", options = { editor_id = editor.block_id, path = file } }),
    }
    if not window then
      rex.call("block.close", { session_id = ctx.session_id, block_id = editor.block_id })
      error(err, 0)
    end
    rex.session.focus_block { block_id = window.block_ids[2] }
    switch_app(ctx, window.block_ids[2])
    return { window_id = window.window_id, tree = window.block_ids[1], view = window.block_ids[2], editor = editor.block_id }
  end

  rex.action {
    name = "unsaved_changes",
    title = "Ask About Unsaved Changes in rex.nvim",
    description = "rex.nvim runs this when a tab with unsaved changes closes.",
    category = "rex.nvim",
    args = { root = "string", files = "string", clean = "boolean?" },
    run = function(ctx, args)
      local answer, why = rex.ui.pick {
        title = "Unsaved changes in " .. (args.root:match("[^/]+$") or "/"),
        timeout = 600,
        items = {
          { id = "save", title = "Save", subtitle = args.files },
          { id = "discard", title = "Discard changes" },
          { id = "reopen", title = "Reopen the project" },
        },
      }
      if answer == "reopen" then
        -- The app can undo the close with all panes in place, if it still has them.
        local app = app_of(ctx)
        if app then rex.client.perform { client_id = app, action = "session.undo_close", timeout_ms = 2000 } end
        open(ctx, { root = args.root, clean = args.clean })
      end
      return { answer = answer, why = why }
    end,
  }

  rex.action {
    name = "open_project",
    title = "Open Project in rex.nvim",
    description = "Open a tab with the project tree and editor, or go to it if the project is open. "
      .. "path is a file to show, or a folder in the project.",
    category = "rex.nvim", keywords = "neovim editor ide",
    args = { root = "string?", path = "string?", clean = "boolean?" },
    run = open,
  }
end
