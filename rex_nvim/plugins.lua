-- Connects plugins to Rex, in the configuration that ships with rex.nvim and in
-- people's own. Runs before either. A plugin that is not known here works as it
-- does in any Neovim: its splits become panes, its large popups floating panes, and
-- its small popups show inside a pane.
local rex = ...
local api = vim.api

local group = api.nvim_create_augroup("RexPlugins", { clear = true })
local function on(event, callback, pattern)
  api.nvim_create_autocmd(event, { group = group, callback = callback, pattern = pattern })
end

-- Change a module as soon as it is loaded, whichever plugin manager does that.
local changes = {}
local function searcher(name)
  if not changes[name] then return end
  for _, other in ipairs(package.loaders) do
    local load = other ~= searcher and other(name)
    if type(load) == "function" then
      return function(...)
        local module, change = load(...), changes[name]
        changes[name] = nil
        if change then change(module) end -- not if lazy.nvim loaded it meanwhile
        return module
      end
    end
  end
end
table.insert(package.loaders, 1, searcher)

-- Installing ------------------------------------------------------------------

-- The first start downloads plugins, which takes a while. Show in the pane what
-- is still missing.
local downloading, downloaded = {}, 0
on({ "PackChangedPre", "PackChanged" }, function(ev)
  if ev.data.kind ~= "install" or vim.v.vim_did_enter == 1 then return end
  local finished = ev.event == "PackChanged"
  downloading[ev.data.spec.name] = not finished or nil
  if finished then downloaded = downloaded + 1 end
  local names = vim.tbl_keys(downloading)
  if #names == 0 then return rex.progress("Starting Neovim…") end
  table.sort(names)
  rex.progress(("Downloading plugins, %d done. Waiting for:\n  %s"):format(downloaded, table.concat(names, "\n  ")))
end)

-- No pane can show a question before Neovim has started. Git waits forever for
-- a server that stops answering, and for a password that nobody can type.
local git = { GIT_TERMINAL_PROMPT = "0", GIT_HTTP_LOW_SPEED_LIMIT = "1000", GIT_HTTP_LOW_SPEED_TIME = "30" }
local add = vim.pack.add
function vim.pack.add(plugins, options)
  if vim.v.vim_did_enter == 1 then return add(plugins, options) end
  local before = {}
  for name, value in pairs(git) do before[name], vim.env[name] = vim.env[name], value end
  local ok, err = pcall(add, plugins, vim.tbl_extend("force", options or {}, { confirm = false }))
  for name in pairs(git) do vim.env[name] = before[name] end
  if not ok then error(err, 0) end
end

-- Colors ----------------------------------------------------------------------

-- "rex" has the colors of Rex's own theme. Every other color scheme brings its
-- own, which needs termguicolors. A terminal would have turned that on.
on("ColorSchemePre", function(ev)
  vim.o.termguicolors = true
  if ev.match == "rex" then vim.opt.runtimepath:append(vim.fs.dirname(vim.env.REX_NVIM_CLIENT) .. "/config") end
end)

-- Keys ------------------------------------------------------------------------

-- Keys that a terminal would not send, so configurations have nothing for them.
vim.keymap.set({ "n", "i", "x" }, "<D-s>", "<cmd>write<cr>", { desc = "Save" })
vim.keymap.set({ "n", "i" }, "<D-z>", "<cmd>undo<cr>", { desc = "Undo" })
vim.keymap.set({ "n", "i" }, "<D-S-z>", "<cmd>redo<cr>", { desc = "Redo" })
vim.keymap.set("n", "<D-/>", "gcc", { remap = true, desc = "Comment line" })
vim.keymap.set("x", "<D-/>", "gc", { remap = true, desc = "Comment selection" })

-- Moving goes through Rex, so it also reaches the tree and terminals.
local directions = { h = "left", j = "down", k = "up", l = "right" }
local function go(lhs, direction)
  vim.keymap.set("n", lhs, function() rex.navigate(direction) end, { desc = "Pane " .. direction })
end
for key, direction in pairs(directions) do
  for _, second in ipairs({ key, "<C-" .. key .. ">", "<" .. direction .. ">" }) do go("<C-w>" .. second, direction) end
end

-- Most configurations have shorter keys for the same, such as <C-h>.
local function shorter_keys()
  for _, map in ipairs(api.nvim_get_keymap("n")) do
    local rhs = (map.rhs or ""):lower()
    local key = rhs:match("^<c%-w>(%a)$") or rhs:match("^<c%-w><c%-(%a)>$") or rhs:match("wincmd (%a)<cr>$")
    if directions[key] then go(map.lhs, directions[key]) end
  end
end
on("VimEnter", shorter_keys)
on("User", vim.schedule_wrap(shorter_keys), "VeryLazy") -- lazy.nvim, for what can wait

-- Pickers ---------------------------------------------------------------------

-- They get a floating pane and fill it, except for small ones at the cursor.
local function icon(title) return "\u{f002} " .. title end

changes["snacks.picker.core.picker"] = function(Picker)
  local init_layout, show, set_layout = Picker.init_layout, Picker.show, Picker.set_layout
  local function floats(picker) return not picker.layout.split and picker.opts.source ~= "select" end
  function Picker:init_layout(...)
    local layout = init_layout(self, ...)
    if floats(self) then self.layout.opts.fullscreen = true end
    return layout
  end
  -- Not when it is created: with a single result it jumps there and never shows.
  function Picker:show()
    if self.shown or self.closed or not floats(self) then return show(self) end
    if self.rex_layer then return end
    self.rex_layer = true
    rex.layer(function(win)
      if vim.bo[api.nvim_win_get_buf(win)].buftype == "" then self._main:set(win) end
      show(self)
    end, icon(self.title))
  end
  -- Closing the pane gives another one the focus, and with it another screen
  -- size. Snacks then lays out a picker that is already gone.
  function Picker:set_layout(...)
    if not self.closed then return set_layout(self, ...) end
  end
end

changes["snacks.picker.core.list"] = function(List)
  local new = List.new
  function List.new(...)
    local list = new(...)
    local on_close = list.win.opts.on_close
    -- For the same reason: it would measure a window that is gone, and fail.
    list.win.opts.on_close = function(win)
      if win.augroup then pcall(api.nvim_clear_autocmds, { group = win.augroup, event = "VimResized" }) end
      if on_close then on_close(win) end
    end
    return list
  end
end

changes["telescope.pickers"] = function(pickers)
  local find = pickers._Picker.find
  function pickers._Picker:find()
    local large = { horizontal = true, vertical = true, flex = true }
    if not large[self.layout_strategy] then return find(self) end
    local fill = { width = { padding = 0 }, height = { padding = 0 } }
    self.layout_config = vim.tbl_deep_extend("force", self.layout_config or {}, fill, { horizontal = fill, vertical = fill })
    local word = vim.fn.expand("<cword>")
    rex.layer(function(win)
      find(self)
      -- Where to open the file: not in the floating pane, which find() takes for the origin.
      self.original_win_id, self.original_bufnr, self.original_cword = win, api.nvim_win_get_buf(win), word
    end, icon(self.prompt_title or "Search"))
  end
end

-- Tree and outline ------------------------------------------------------------

local function close() vim.cmd.close() end -- the pane, not just its buffer

changes["neo-tree"] = function(tree)
  local setup = tree.setup
  function tree.setup(config)
    config = vim.tbl_deep_extend("keep", config or {}, { window = { mappings = { q = close } } })
    config.event_handlers = vim.list_extend({ { event = "file_open_requested", handler = rex.tree_open } },
      config.event_handlers or {})
    return setup(config)
  end
end

-- Anything that would put the project's files beside the editor goes to the pane.
changes["neo-tree.command"] = function(command)
  local execute = command.execute
  function command.execute(args, ...)
    local config = require("neo-tree").ensure_config()
    local position = args.position or config.window.position
    local files = (args.source or config.default_source) == "filesystem"
    if files and args.action ~= "close" and (position == "left" or position == "right") then return rex.tree() end
    return execute(args, ...)
  end
end

changes["aerial"] = function(aerial)
  local setup = aerial.setup
  function aerial.setup(options)
    return setup(vim.tbl_deep_extend("force", { keymaps = { q = close } }, options or {}, {
      attach_mode = "global", layout = { resize_to_content = false },
      ignore = { wintypes = false }, -- a pane counts as a floating window
    }))
  end
  aerial.toggle, aerial.open = rex.outline, rex.outline
end

-- Each fills the current window, which is a new pane. previous is the one before it.
rex.sidebars = {
  tree = function()
    require("neo-tree.command").execute({ source = "filesystem", position = "current", dir = vim.uv.cwd() })
  end,
  outline = function(win, previous) require("aerial").open_in_win(win, previous) end,
}

local needs = { tree = "neo-tree", outline = "aerial" }
function rex.has(sidebar) return (pcall(require, needs[sidebar])) end

--- What to do for a configuration without the plugin of a sidebar.
function rex.instead(sidebar)
  if sidebar == "tree" and _G.Snacks and pcall(function() Snacks.explorer.open() end) then return end
  vim.notify(("The %s needs %s"):format(sidebar, sidebar == "tree" and "neo-tree.nvim" or "aerial.nvim"), vim.log.levels.WARN)
end

-- Neo-tree's follow_current_file only follows side splits, not position=current.
-- Target this exact window: other Rex tabs can have their own trees.
function rex.reveal_file(win, path)
  local manager = require("neo-tree.sources.manager")
  local state = manager.get_state_for_window(win)
  if not state or state.name ~= "filesystem" or not state.path or not vim.fs.relpath(state.path, path) then return end
  if not require("neo-tree.ui.renderer").focus_node(state, path, true) and vim.uv.fs_stat(path) then
    manager.navigate(state, state.path, path)
  end
end
