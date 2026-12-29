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

-- Rex.app starts its server with a short PATH that does not have its own rex.
-- "Current" follows the release channel.
local function find_rex()
  local mac = rex.fs.home_dir() .. "/Library/Application Support/com.superlogical.rex/"
    .. "RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
  return rex.fs.exists(mac) and mac or "rex"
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

local function ask(ctx, block, method, args)
  local result, err = rex.call("block.method", {
    session_id = ctx.session_id, block_id = block, method = method, args = args,
  })
  result = result and (result.result or result)
  return type(result) == "table" and result or nil, err
end

local function blocks(ctx)
  local result = rex.call("session.list_blocks", { session_id = ctx.session_id })
  return result and result.blocks or {}
end

-- Where the program in the focused pane is. "pwd" would only know what a shell
-- has reported, and most shells report nothing.
local function pane_directory(ctx)
  local result = ctx.block_id and ask(ctx, ctx.block_id, "process")
  if not result then return end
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
  for _, block in ipairs(blocks(ctx)) do
    if block.block_id == ctx.block_id then app = block.owner end
    if block.block_id == view then window = block.window_id end
  end
  return app, window
end

-- If Rex closes all the tiles at once, there may be no editor left to
-- put the shell beside. Remember the neighboring subtree for that case.
local function beside(node, id)
  local split = node.split
  if not split then return end
  local side, other
  if split.before.block_id == id then
    side, other = "before", split.after
  elseif split.after.block_id == id then
    side, other = "after", split.before
  else
    return beside(split.before, id) or beside(split.after, id)
  end
  return {
    anchor_id = other.block_id or other.split.split_id, side = side,
    direction = split.direction, ratio = split.ratio,
  }
end

local function shell_pane(ctx)
  local snapshot, err = rex.call("session.view", { session_id = ctx.session_id })
  if not snapshot then error(err, 0) end
  for _, window in ipairs(snapshot.windows or {}) do
    for _, layer in ipairs(window.layers) do
      for _, block in ipairs(layer.blocks or {}) do
        if block.block_id == ctx.block_id and block.flavor == "com.superlogical.terminal.shell" then
          return {
            block_id = ctx.block_id, window_id = window.window_id, layer_id = layer.layer_id,
            beside = beside(layer.layout, ctx.block_id), label = window.label,
          }
        end
      end
    end
  end
  error("same_tab requires a shell pane", 0)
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
local function reopen(ctx, root, file, review, clean)
  for _, block in ipairs(blocks(ctx)) do
    if block.flavor == "dev.floatdrop.rex.nvim.view" then
      local shown = ask(ctx, block.block_id, "open", { root = root, path = file, review = review, clean = clean })
      if shown and shown.view then
        shown.window_id = block.window_id
        return shown
      end
    end
  end
end

-- Shortcuts of the Rex app that an editor needs, with what they do elsewhere.
local shared_keys = {
  ["cmd+p"] = { action = "pane.go_to", code = "key_p", char = "p", project = true },
  ["cmd+/"] = { action = "client.sidebar.toggle", code = "slash", char = "/" },
}

local function in_editor(ctx, key)
  for _, block in ipairs(blocks(ctx)) do
    if block.block_id == ctx.block_id then
      local pane = block.flavor:match("^dev%.floatdrop%.rex%.nvim%.(.+)$")
      return pane == "view" or key.project and (pane == "tree" or pane == "outline")
    end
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
      if not in_editor(ctx, key) then return rex.client.queue(key.action) end
      local ok, err = rex.block(ctx.block_id):event {
        type = "key", key = key.code, mods = "super", consumed_mods = "", text = "",
        unshifted_codepoint = key.char:byte(), composing = false, action = "press",
      }
      if not ok then error(err, 0) end
    end,
  }
  for key in pairs(shared_keys) do rex.bind(key, "editor_key", { key = key }) end
end

-- Text for a shell would run as commands, and in a multiplexer it could land anywhere.
local not_agents = {}
for name in ("sh bash zsh fish dash ksh tcsh nu pwsh login rex tmux screen zellij ssh mosh"):gmatch("%S+") do
  not_agents[name] = true
end

-- The process ID and name of the program in a terminal, if it may be an agent.
local function agent_in(ctx, pane)
  local result = pane and ask(ctx, pane, "process")
  local program = result and result.foreground
  local name = type(program) == "table" and (program.name or ""):match("[^/]*$"):gsub("^%-", "")
  if name and program.pid and not not_agents[name] then return program.pid, name end
end

local function git(root, ...)
  local result, err = rex.exec({ "git", "-C", root, ... }, { env = { PATH = rex.exec.login_path() } })
  if not result then error("git: " .. tostring(err), 0) end
  return result.ok and (result.stdout or ""):gsub("%s+$", "") or nil
end

local function commit(root, name)
  return name:sub(1, 1) ~= "-" and git(root, "rev-parse", "--verify", "--quiet", name .. "^{commit}")
end

-- What to compare. Fails with a reason that helps an agent to call again.
local function range(root, base, target)
  local name = root:match("[^/]+$") or root
  for _, given in ipairs({ base or false, target or false }) do
    if given and not commit(root, given) then error("No such branch or commit in " .. name .. ": " .. given, 0) end
  end
  if target == git(root, "rev-parse", "--abbrev-ref", "HEAD") or target == "HEAD" then
    base, target = base or false, nil
  end
  if not base and (target or base == false) then
    local remote = git(root, "symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD")
    for _, candidate in ipairs({ remote or "main", "main", "master" }) do
      if not base and commit(root, candidate) then base = candidate end
    end
    if not base then error("Pass base=BRANCH to compare with. There is no main or master in " .. name, 0) end
  end
  if target then
    if git(root, "diff", "--quiet", base .. "..." .. target) then
      error(("Nothing to review: %s adds nothing to %s"):format(target, base), 0)
    end
    return base, target
  end
  local status = git(root, "status", "--porcelain") or ""
  if not base then
    if status == "" then
      error("Nothing to review: everything in " .. name .. " is committed. Pass base=BRANCH to review commits.", 0)
    end
    return
  end
  local fork = git(root, "merge-base", base, "HEAD")
  if not fork then error(("%s has no commit in common with %s"):format(name, base), 0) end
  if status == "" and git(root, "diff", "--quiet", fork) then
    error(("Nothing to review: %s does not differ from %s"):format(name, base), 0)
  end
  return base
end

return function(options)
  options = options or {}
  if options.keys ~= false then share_keys() end
  -- Rex has no public way yet to run a block plugin that is written in Lua. Its
  -- address is only known to the process that it starts, hence the shell.
  rex.plugin {
    name = "rex.nvim",
    command = {
      "/bin/sh", "-c", 'exec "$REX_NVIM_REX" __internal lua-plugin --root "$1" --file "$2" --endpoint "$REX_SERVER"',
      "rex.nvim", dir:match("^(.*)/"), dir .. "/init.lua", version(),
    },
    env = { REX_NVIM_BINARY = options.nvim or find_nvim(), REX_NVIM_REX = options.rex or find_rex() },
  }

  local flavor = "dev.floatdrop.rex.nvim."

  local function launch(ctx, editor_options, label, layout)
    local shell = editor_options.shell
    editor_options.session_id = ctx.session_id
    local editor, err = rex.session.new_block { flavor = flavor .. "editor", options = editor_options }
    if not editor then error(err, 0) end
    local window
    if shell then
      -- Build the entire replacement first. Detaching the shell then collapses
      -- only this temporary split, leaving every surrounding split intact.
      window, err = rex.session.new_split {
        anchor_id = shell.block_id, direction = "horizontal", side = "after", layout = layout(editor.block_id),
      }
      if window then
        window.window_id = shell.window_id
        local parked
        parked, err = rex.call("session.detach_block", { session_id = ctx.session_id, block_id = shell.block_id })
        if not parked then
          for _, id in ipairs(window.block_ids) do
            rex.call("block.close", { session_id = ctx.session_id, block_id = id })
          end
          window = nil
        end
      end
    else
      window, err = rex.session.new_window { window_label = label, layout = layout(editor.block_id) }
    end
    if not window then
      rex.call("block.close", { session_id = ctx.session_id, block_id = editor.block_id })
      error(err, 0)
    end
    local view = window.block_ids[#window.block_ids]
    rex.session.focus_block { block_id = view }
    switch_app(ctx, view)
    window.editor = editor.block_id
    return window
  end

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

    -- Each shell waits for its own panes, even when they share one Neovim.
    local shown = not args.same_tab and reopen(ctx, root, file, nil, args.clean)
    if shown then
      switch_app(ctx, shown.view)
      return shown
    end

    local options = { root = root, clean = args.clean == true, shell = args.same_tab and shell_pane(ctx) or nil }
    local tab = launch(ctx, options, root:match("[^/]+$") or "/", function(editor)
      local view = rex.layout.block { flavor = flavor .. "view", options = { editor_id = editor, path = file } }
      if options.clean then return view end
      return rex.layout.horizontal(0.2, rex.layout.block {
        flavor = flavor .. "tree", options = { root = root, session_id = ctx.session_id, editor_id = editor },
      }, view)
    end)
    return {
      window_id = tab.window_id, shell = options.shell and options.shell.block_id, editor = tab.editor,
      root = root, tree = not options.clean and tab.block_ids[1] or nil, view = tab.block_ids[#tab.block_ids],
    }
  end

  local function review(ctx, args)
    local path = args.path and resolve(ctx, args.path) or pane_directory(ctx)
    local shown = not path and ctx.block_id and ask(ctx, ctx.block_id, "state")
    if shown then path = shown.root or shown.path ~= "" and shown.path or nil end
    path = path or rex.fs.home_dir()
    local info = rex.fs.stat(path)
    local folder = info and info.kind == "directory" and path or path:match("^(.+)/[^/]+$") or "/"
    local root = git(folder, "rev-parse", "--show-toplevel")
    if not root then error("Not a git repository: " .. folder, 0) end
    root = rex.fs.realpath(root) or root

    local base, target = range(root, args.base, args.target)
    local pid, agent = agent_in(ctx, ctx.block_id)
    local request = rex.json.encode({ base = base, target = target, from = { pane = ctx.block_id, pid = pid } })
    local message = agent and ("The review is open. The comments arrive here as the next message to %s, "
      .. "once the person finishes. End your turn now and wait for them."):format(agent)
      or "The review is open. The comments go to the clipboard."
    local title = (args.title or ""):gsub("%s+", " "):match("^ ?(.-) ?$")
    if title == "" then title = nil end

    local open_review = reopen(ctx, root, nil, request)
    if open_review then
      local other = rex.json.decode(open_review.review)
      switch_app(ctx, open_review.view)
      if other.base ~= base or other.target ~= target then
        message = "Another review of this project was open already, and is shown instead. " .. message
      elseif title then
        rex.call("session.set_window_label", {
          session_id = ctx.session_id, window_id = open_review.window_id, label = title,
        })
      end
      return { view = open_review.view, message = message }
    end
    local tab = launch(ctx, { root = root, review = request }, title or "Review " .. (root:match("[^/]+$") or "/"), function(editor)
      return rex.layout.block { flavor = flavor .. "view", options = { editor_id = editor } }
    end)
    return { window_id = tab.window_id, view = tab.block_ids[1], message = message }
  end

  rex.action {
    name = "unsaved_changes",
    title = "Ask About Unsaved Changes in rex.nvim",
    description = "rex.nvim runs this when a project with unsaved changes closes.",
    category = "rex.nvim",
    args = { root = "string", files = "string", clean = "boolean?", review = "boolean?" },
    run = function(ctx, args)
      local items = {
        { id = "save", title = "Save", subtitle = args.files },
        { id = "discard", title = "Discard changes" },
      }
      if not args.review then items[3] = { id = "reopen", title = "Reopen the project" } end
      local answer, why = rex.ui.pick {
        title = "Unsaved changes in " .. (args.root:match("[^/]+$") or "/"), timeout = 600, items = items,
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
      .. "With same_tab=true, replace the calling shell pane until the last editor pane closes. "
      .. "With clean=true, omit plugins and the tree. path is a file to show, or a folder in the project.",
    category = "rex.nvim", keywords = "neovim editor ide",
    args = { root = "string?", path = "string?", clean = "boolean?", same_tab = "boolean?" },
    run = open,
  }

  rex.action {
    name = "review",
    title = "Review Changes in rex.nvim",
    description = "Open a tab where a person reviews the changes in a project and comments on them. "
      .. "Run from a coding agent's pane, it sends the comments to that agent at the end. "
      .. "path is a folder in the project. base is a branch or commit to compare with, "
      .. "and target a branch other than the current one. Without them it shows what is not committed. "
      .. "title names the tab, and should say in a few words what the changes are about.",
    category = "rex.nvim", keywords = "diff comments agent git",
    args = { path = "string?", base = "string?", target = "string?", title = "string?" },
    run = review,
  }

  rex.action {
    name = "review_done",
    title = "Finish a Review in rex.nvim",
    description = "rex.nvim runs this at the end of a review. It gives the comments to the agent that asked for "
      .. "them, if it still runs, and goes back to its pane.",
    category = "rex.nvim",
    args = { pane = "string", pid = "integer?", text = "string?" },
    run = function(ctx, args)
      local sent = false
      if args.text and args.pid and agent_in(ctx, args.pane) == args.pid then
        sent = ask(ctx, args.pane, "input", { parts = { { paste = args.text }, { key = "enter" } } }) ~= nil
      end
      if sent or not args.pid then
        rex.call("session.focus_block", { session_id = ctx.session_id, block_id = args.pane })
        switch_app(ctx, args.pane)
      end
      return { sent = sent }
    end,
  }
end
