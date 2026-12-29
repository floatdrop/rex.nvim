-- The editor configuration that ships with rex.nvim. It leaves out what Rex
-- does itself: tab bar, window layout, terminals and sessions.
-- Your own settings and plugins go in ~/.config/rex.nvim/init.lua, which runs last.
local rex = require("rex_nvim")
vim.g.mapleader, vim.g.maplocalleader = " ", "\\"

local options = {
  autocomplete = true, completeopt = "menuone,noselect,popup,fuzzy", pumheight = 12, pumborder = "rounded",
  clipboard = "unnamedplus", confirm = true, cursorline = true, expandtab = true, shiftwidth = 2, tabstop = 2,
  foldlevel = 99, grepprg = "rg --vimgrep", ignorecase = true, smartcase = true, inccommand = "nosplit",
  linebreak = true, list = true, number = true, relativenumber = true, scrolloff = 4, sidescrolloff = 8,
  signcolumn = "yes", smartindent = true, splitbelow = true, splitright = true,
  timeoutlen = 300, undofile = true, undolevels = 10000, updatetime = 200, winborder = "rounded", wrap = false,
}
for name, value in pairs(options) do vim.o[name] = value end
vim.opt.listchars = { tab = "  ", trail = "·", nbsp = "␣" }
vim.opt.shortmess:append("WIcCs")

-- Plugins ---------------------------------------------------------------------

local plugins = {}
for _, repository in ipairs({
  "folke/snacks.nvim", "folke/which-key.nvim", "folke/flash.nvim", "nvim-mini/mini.nvim",
  "neovim/nvim-lspconfig", "mason-org/mason.nvim", "nvim-treesitter/nvim-treesitter",
  "stevearc/conform.nvim", "lewis6991/gitsigns.nvim", "stevearc/aerial.nvim", "nvim-lua/plenary.nvim",
}) do
  plugins[#plugins + 1] = { src = "https://github.com/" .. repository }
end

plugins[#plugins + 1] = { src = "https://github.com/MunifTanjim/nui.nvim", version = "0.4.0" }
plugins[#plugins + 1] = { src = "https://github.com/nvim-neo-tree/neo-tree.nvim", version = "3.42.0" }

-- Only a review needs these, and it uses parts of them that are not documented.
-- So these are the versions that the tests ran with.
if rex.reviewing then
  for repository, version in pairs({
    ["georgeguimaraes/review.nvim"] = "v1.14.1", ["esmuellert/codediff.nvim"] = "v4.2.2",
  }) do
    plugins[#plugins + 1] = { src = "https://github.com/" .. repository, version = version }
  end
end

-- The first start downloads them, which takes a while. Show in the pane what
-- is still missing.
local downloading, downloaded = {}, 0
vim.api.nvim_create_autocmd({ "PackChangedPre", "PackChanged" }, { callback = function(ev)
  if ev.data.kind ~= "install" or vim.v.vim_did_enter == 1 then return end
  local finished = ev.event == "PackChanged"
  downloading[ev.data.spec.name] = not finished or nil
  if finished then downloaded = downloaded + 1 end
  local names = vim.tbl_keys(downloading)
  if #names == 0 then return rex.progress("Starting Neovim…") end
  table.sort(names)
  rex.progress(("Downloading plugins, %d done. Waiting for:\n  %s"):format(downloaded, table.concat(names, "\n  ")))
end })

-- Git waits forever for a server that stops answering, and for a password
-- that nobody can type here.
local git = { GIT_TERMINAL_PROMPT = "0", GIT_HTTP_LOW_SPEED_LIMIT = "1000", GIT_HTTP_LOW_SPEED_TIME = "30" }
local before = {}
for name, value in pairs(git) do before[name], vim.env[name] = vim.env[name], value end
local complete, failure = pcall(vim.pack.add, plugins, { confirm = false })
for name in pairs(git) do vim.env[name] = before[name] end
if not complete then
  rex.notice("rex.nvim could not download its plugins.\n\n"
    .. (failure:match("fatal: ([^\n]+)") or failure:match("No `git` executable") or failure)
    .. "\n\nPress any key to edit without search, completion and the other extras."
    .. "\nTo try again, quit with :qa and reopen the project.")
  return
end

if rex.reviewing then
  rex.progress("Loading the changes…\nThe first review downloads a library that compares files.")
  local loaded, reason = pcall(require, "codediff.core.diff")
  if not loaded then
    return rex.notice("The review could not start.\n\n" .. tostring(reason) .. "\n\nClose this tab and try again.")
  end
end

-- Neovim ignores folders that were missing when it started, and on the first
-- start that includes the one for tree-sitter parsers.
vim.o.runtimepath = vim.o.runtimepath

-- The colors of Rex's own theme, from colors/rex.lua. Every other color scheme
-- brings its own, which needs termguicolors.
vim.opt.runtimepath:append(vim.fs.dirname(vim.env.REX_NVIM_CLIENT) .. "/config")
vim.api.nvim_create_autocmd("ColorSchemePre", { callback = function() vim.o.termguicolors = true end })
vim.cmd.colorscheme("rex")

require("mini.icons").setup()
require("mini.icons").mock_nvim_web_devicons()
require("neo-tree").setup({
  filesystem = { hijack_netrw_behavior = "disabled", use_libuv_file_watcher = true, bind_to_cwd = false },
  window = { mappings = {
    ["<space>"] = "none", -- Space is the leader, including in the tree.
    ["q"] = function() vim.cmd.close() end, -- close the pane, not just its buffer
  } },
  event_handlers = { { event = "file_open_requested", handler = rex.tree_open } },
})

require("aerial").setup({
  attach_mode = "global", layout = { resize_to_content = false },
  ignore = { wintypes = false }, -- a pane counts as a floating window
  keymaps = { ["q"] = function() vim.cmd.close() end, ["<leader>q"] = "<nop>" },
  post_jump_cmd = "normal! ^zvzz",
  -- Anywhere on the line of a symbol is at the symbol, not only from its name on.
  post_parse_symbol = function(_, item)
    if item.selection_range then item.selection_range.col = 0 end
    return true
  end,
})

-- Each fills the current window, which is a new pane. previous is the one before it.
rex.sidebars = {
  tree = function()
    require("neo-tree.command").execute({ source = "filesystem", position = "current", dir = vim.uv.cwd() })
  end,
  outline = function(win, previous) require("aerial").open_in_win(win, previous) end,
}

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

require("mini.ai").setup()
require("mini.pairs").setup()
require("mini.surround").setup({ mappings = {
  add = "gsa", delete = "gsd", find = "gsf", find_left = "gsF", highlight = "gsh", replace = "gsr", update_n_lines = "gsn",
} })
require("flash").setup()
require("gitsigns").setup()
require("which-key").setup({ preset = "helix", spec = {
  { "<leader>b", group = "buffer" }, { "<leader>c", group = "code" }, { "<leader>f", group = "find" },
  { "<leader>g", group = "git" }, { "<leader>s", group = "search" }, { "<leader>r", group = "run" },
  { "<leader>w", group = "pane" }, { "gs", group = "surround" },
} })
require("mason").setup()
require("snacks").setup({
  notifier = { enabled = true }, input = { enabled = true }, bigfile = { enabled = true },
  picker = {
    enabled = true, ui_select = true,
    -- Pickers get a floating Rex pane of their own, so they can fill it.
    layout = { preset = "default", fullscreen = true },
    win = { list = { on_close = function(win)
      if win.augroup then pcall(vim.api.nvim_clear_autocmds, { group = win.augroup, event = "VimResized" }) end
    end } },
  },
})

-- Closing a picker's pane gives another pane the focus, and with it another
-- screen size. Snacks then lays out a picker that is already gone, and fails to
-- measure its list, which on_close above prevents.
local Picker = require("snacks.picker.core.picker")
local set_layout = Picker.set_layout
function Picker:set_layout(...)
  if not self.closed then return set_layout(self, ...) end
end

-- Languages -------------------------------------------------------------------

-- Servers start when they are on PATH or installed with :Mason.
local servers = {
  "bashls", "clangd", "cssls", "gopls", "html", "jsonls", "lua_ls", "marksman", "pyright", "ruff",
  "rust_analyzer", "tailwindcss", "ts_ls", "yamlls", "zls",
}
vim.lsp.config("lua_ls", { settings = { Lua = {
  runtime = { version = "LuaJIT" }, diagnostics = { globals = { "vim", "rex" } }, workspace = { checkThirdParty = false },
} } })
for _, name in ipairs(servers) do
  local config = vim.lsp.config[name]
  local command = config and config.cmd
  if type(command) ~= "table" or vim.fn.executable(command[1]) == 1 then vim.lsp.enable(name) end
end
vim.diagnostic.config({
  severity_sort = true, virtual_text = { spacing = 4, prefix = "●" }, float = { source = true },
  signs = { text = { "✗", "▲", "●", "●" } },
})

require("conform").setup({
  formatters_by_ft = {
    go = { "goimports", "gofmt", stop_after_first = true }, lua = { "stylua" }, python = { "ruff_format" },
    rust = { "rustfmt" }, sh = { "shfmt" }, zig = { "zigfmt" },
    javascript = { "prettier" }, typescript = { "prettier" }, typescriptreact = { "prettier" },
    css = { "prettier" }, html = { "prettier" }, json = { "prettier" }, markdown = { "prettier" }, yaml = { "prettier" },
  },
  format_on_save = function()
    if vim.g.autoformat ~= false then return { timeout_ms = 2000, lsp_format = "fallback" } end
  end,
})

local group = vim.api.nvim_create_augroup("RexConfig", { clear = true })
local function on(event, callback, pattern)
  vim.api.nvim_create_autocmd(event, { group = group, callback = callback, pattern = pattern })
end

-- Highlight with tree-sitter, fetching a parser the first time it is needed.
local requested = {}
local function highlight(buf)
  if vim.bo[buf].buftype ~= "" or vim.bo[buf].filetype == "" or pcall(vim.treesitter.start, buf) then return end
  local language = vim.treesitter.language.get_lang(vim.bo[buf].filetype)
  if not language or requested[language] or vim.fn.executable("tree-sitter") == 0 then return end
  local parsers = require("nvim-treesitter")
  -- Its progress would wrap in a narrow pane and ask for Enter. Errors still show.
  pcall(function() require("nvim-treesitter.log").Logger.info = function() end end)
  if not vim.tbl_contains(parsers.get_available(), language) then return end
  requested[language] = true
  parsers.install(language):await(vim.schedule_wrap(function()
    if vim.api.nvim_buf_is_valid(buf) then pcall(vim.treesitter.start, buf) end
    pcall(require("aerial").refetch_symbols, buf)
  end))
end
on("FileType", function(ev) highlight(ev.buf) end)
on("PackChanged", function(ev)
  if ev.data.spec.name == "nvim-treesitter" and ev.data.kind == "update" then vim.cmd("TSUpdate") end
end)
-- Diagnostics that arrive during insert mode wait for InsertLeave in their own
-- buffer. For a file that is not the one being typed in, that may never come.
local waiting = {}
on("DiagnosticChanged", function(ev)
  if vim.api.nvim_get_mode().mode:match("^i") then waiting[ev.buf] = true end
end)
on("ModeChanged", function()
  local buffers = waiting
  waiting = {}
  vim.schedule(function()
    for buf in pairs(buffers) do
      if vim.api.nvim_buf_is_loaded(buf) then vim.diagnostic.show(nil, buf) end
    end
  end)
end, "i*:n*")
-- Completing words is for files, not for the search box of a picker.
on("InsertEnter", function(ev)
  if vim.bo[ev.buf].buftype ~= "" then vim.bo[ev.buf].autocomplete = false end
end)
on("TextYankPost", function() (vim.hl.hl_op or vim.hl.on_yank)() end) -- hl_op is new in Neovim 0.13
on("BufReadPost", function(ev)
  local mark = vim.api.nvim_buf_get_mark(ev.buf, '"')
  if mark[1] > 1 and mark[1] <= vim.api.nvim_buf_line_count(ev.buf) then pcall(vim.api.nvim_win_set_cursor, 0, mark) end
end)
on("LspAttach", function(ev)
  local client = vim.lsp.get_client_by_id(ev.data.client_id)
  if client and client:supports_method("textDocument/completion") then
    vim.lsp.completion.enable(true, client.id, ev.buf, { autotrigger = true })
  end
end)

-- Keys ------------------------------------------------------------------------

local function map(keys, action, description, mode)
  for _, key in ipairs(type(keys) == "table" and keys or { keys }) do
    vim.keymap.set(mode or "n", key, action, { desc = description, silent = true })
  end
end

-- Project actions run in a file pane even when triggered from a sidebar. Rex gives
-- us the shifted character in a chord (Cmd-Shift-F is "cmd+F").
local chords = { ["<D-p>"] = "cmd+p", ["<D-S-f>"] = "cmd+F", ["<D-S-p>"] = "cmd+P", ["<C-/>"] = "ctrl+/" }
local function project(keys, action, description)
  for _, key in ipairs(type(keys) == "table" and keys or { keys }) do
    local shortcut = chords[key] or key:gsub("<leader>", " "):gsub("<space>", " ")
    rex.shortcuts[shortcut] = action
    map(key, function() rex.project(shortcut) end, description)
  end
end

local function pick(source, options_for)
  return function()
    local settings = options_for and options_for() or {}
    rex.layer(function() Snacks.picker.pick(source, settings) end, "\u{f002} " .. Snacks.picker.util.title(source))
  end
end

project({ "<leader><space>", "<leader>ff", "<D-p>" }, pick("files"), "Find file")
project({ "<leader>/", "<leader>sg", "<D-S-f>" }, pick("grep"), "Search in project")
project({ "<leader>,", "<leader>fb" }, pick("buffers"), "Open buffers")
project("<leader>fr", pick("recent"), "Recent files")
project("<leader>fc", pick("files", function() return { cwd = vim.fn.stdpath("config") } end), "Config files")
map("<leader>ss", pick("lsp_symbols"), "Symbols in file")
project("<leader>sS", pick("lsp_workspace_symbols"), "Symbols in project")
project("<leader>sd", pick("diagnostics"), "Problems")
project("<leader>sk", pick("keymaps"), "Keys")
project("<leader>sh", pick("help"), "Help")
map("<leader>su", pick("undo"), "Undo history")
project("<leader>sR", pick("resume"), "Resume last search")
map("<leader>sw", function()
  local word = vim.fn.expand("<cword>")
  rex.layer(function() Snacks.picker.grep_word({ search = word }) end, "\u{f002} " .. word)
end, "Search word")
project({ "<D-S-p>", "<leader>:" }, pick("commands"), "Commands")

map("gd", vim.lsp.buf.definition, "Go to definition")
map("gD", vim.lsp.buf.declaration, "Go to declaration")
map("gy", vim.lsp.buf.type_definition, "Go to type")
map("gr", vim.lsp.buf.references, "References")
map("gI", vim.lsp.buf.implementation, "Implementations")
for _, key in ipairs({ "grr", "gra", "grn", "gri", "grt", "grx" }) do pcall(vim.keymap.del, "n", key) end
map("<leader>ca", vim.lsp.buf.code_action, "Code action", { "n", "x" })
map("<leader>cr", vim.lsp.buf.rename, "Rename symbol")
project("<leader>cs", rex.outline, "Symbols outline")
map("<leader>cd", vim.diagnostic.open_float, "Line diagnostics")
map("<leader>cf", function() require("conform").format({ lsp_format = "fallback" }) end, "Format", { "n", "x" })
map("<leader>cm", "<cmd>Mason<cr>", "Install tools")

project("<leader>gg", function() rex.terminal({ "lazygit" }, { kind = "layer" }) end, "Lazygit")
project("<leader>gs", pick("git_status"), "Changed files")
project("<leader>gl", pick("git_log"), "Log")
map("<leader>gb", function() require("gitsigns").blame_line({ full = true }) end, "Blame line")
map("<leader>gd", function() require("gitsigns").diffthis() end, "Diff file")
map("<leader>gp", function() require("gitsigns").preview_hunk() end, "Preview change")
project("<leader>gv", rex.review, "Review changes")
map("<leader>gr", function() require("gitsigns").reset_hunk() end, "Revert change")
map("<leader>ga", function() require("gitsigns").stage_hunk() end, "Stage change")
map("]h", function() require("gitsigns").nav_hunk("next") end, "Next change")
map("[h", function() require("gitsigns").nav_hunk("prev") end, "Previous change")

map({ "s" }, function() require("flash").jump() end, "Jump", { "n", "x", "o" })
map({ "S" }, function() require("flash").treesitter() end, "Select syntax node", { "n", "x", "o" })
map({ "<S-l>", "]b" }, "<cmd>bnext<cr>", "Next buffer")
map({ "<S-h>", "[b" }, "<cmd>bprevious<cr>", "Previous buffer")
map("<leader>bd", function() Snacks.bufdelete() end, "Close buffer")
map("<esc>", "<cmd>nohlsearch<cr><esc>", "Clear search")
map("<D-s>", "<cmd>write<cr>", "Save", { "n", "i", "x" })
map("<D-z>", "<cmd>undo<cr>", "Undo", { "n", "i" })
map("<D-S-z>", "<cmd>redo<cr>", "Redo", { "n", "i" })
vim.keymap.set("n", "<D-/>", "gcc", { remap = true, desc = "Comment line" })
vim.keymap.set("x", "<D-/>", "gc", { remap = true, desc = "Comment selection" })
map("q:", "<nop>", "")

-- Panes. Moving goes through Rex, so it also reaches the tree and terminals.
for key, direction in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
  map({ "<C-" .. key .. ">", "<C-w>" .. key }, function() rex.navigate(direction) end, "Pane " .. direction)
end
project({ "<leader>e", "<leader>fe" }, rex.tree, "Project tree")
map({ "<leader>wv", "<leader>|" }, function() rex.open("right") end, "Split right")
map({ "<leader>ws", "<leader>-" }, function() rex.open("below") end, "Split below")
map("<leader>wt", function() rex.open("tab") end, "Open in a tab")
map({ "<leader>wz", "<leader>wm" }, rex.zoom, "Zoom")
map("<leader>wd", "<cmd>close<cr>", "Close")
project({ "<leader>rt", "<C-/>" }, function() rex.terminal() end, "Terminal")

-- Tests run in a Rex terminal: they keep going if the editor stops, and their
-- output is a pane like any other. Set vim.g.rex_test to use another command.
local tests = {
  { "build.zig", { "zig", "build", "test" } }, { "go.mod", { "go", "test", "./..." } },
  { "Cargo.toml", { "cargo", "test" } }, { "package.json", { "npm", "test" } },
  { "pyproject.toml", { "pytest" } }, { "Makefile", { "make", "test" } },
}
project("<leader>rr", function()
  local command, folder = vim.g.rex_test, nil
  local file = vim.api.nvim_buf_get_name(0)
  for _, entry in ipairs(tests) do
    local marker = not command and vim.fs.find(entry[1], { upward = true, path = file ~= "" and vim.fs.dirname(file) or vim.uv.cwd() })[1]
    if marker then command, folder = entry[2], vim.fs.dirname(marker) end
  end
  if not command then return vim.notify("No test command found. Set vim.g.rex_test.", vim.log.levels.WARN) end
  if type(command) == "string" then command = { vim.o.shell, "-c", command } end
  rex.terminal(command, { cwd = folder, label = "Tests", keep = true })
end, "Run tests")

-- A tree-sitter CLI builds the parsers. Mason has one for hosts without it.
vim.schedule(function()
  if vim.fn.executable("tree-sitter") == 1 then return end
  local registry = require("mason-registry")
  registry.refresh(function()
    local ok, package = pcall(registry.get_package, "tree-sitter-cli")
    if not ok or package:is_installed() or package:is_installing() then return end
    package:install({}, vim.schedule_wrap(function()
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(buf) then highlight(buf) end
      end
    end))
  end)
end)

-- One pane per file, with removed lines above the new ones. "t" shows both versions.
if rex.reviewing then
  require("codediff").setup({
    diff = { layout = "inline" }, highlights = { char_insert = "RexInserted", char_delete = "RexDeleted" },
  })
end

local user = vim.fn.stdpath("config") .. "/init.lua"
if vim.uv.fs_stat(user) then
  local ok, err = pcall(dofile, user)
  if not ok then vim.schedule(function() vim.notify(err, vim.log.levels.ERROR, { title = user }) end) end
end
