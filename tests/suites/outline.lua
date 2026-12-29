local T = ...
T.write(T.root .. "/guide.md", { "# Guide", "", "Intro", "", "## Install", "", "Steps", "", "### Linux", "", "apt", "", "## Use", "", "Run it" })
T.write(T.root .. "/shop.x", { "type Cart", "  field items", "  func add", "    var total", "  func clear", "end", "", "func main", "end" })
local tab = T.open(true)
local view = tab.view
T.ex(view, "edit guide.md")
T.wait("the file", function() return T.state(view).path == T.root .. "/guide.md" end)

local function open(from, known)
  T.ex(from, "RexOutline")
  return T.new_block("nvim.outline", known or {}, 40, 12)
end
local function shows(id, ...)
  local names = { ... }
  T.wait(table.concat(names, ", "), function()
    local screen, at = T.screen(id), 0
    for _, name in ipairs(names) do
      at = screen:find(name, at + 1, true)
      if not at then return false end
    end
    return true
  end)
end
local function hides(id, name) T.wait(name .. " to be hidden", function() return not T.screen(id):find(name, 1, true) end) end
-- The outline marks where the editor is by moving its own cursor there.
local function selected(id, name)
  T.wait(name .. " to be selected", function()
    local line = T.state(id).cursor[1]
    return vim.split(T.screen(id), "\n")[line]:find(name, 1, true)
  end)
end
local function cursor(id, line) T.wait("line " .. line, function() return T.state(id).cursor[1] == line end) end
local function focus(id)
  T.focus(id)
  T.wait("focus", function() return T.state(id).active end)
end
local function mouse(id, action, x, y)
  T.cli("api", "call", "-s", T.sid, "block.event", vim.json.encode({
    block_id = id, event = { type = "mouse", payload = { action = action, button = "left", x = x, y = y } } }))
end

local outline = open(view)
T.equal(T.title(outline), "\u{eb5b} Outline", "The title of the outline")
shows(outline, "Guide", "Install", "Linux", "Use", "Outline")
T.wait("focus on the outline", function() return T.focused() == outline end)
T.pass("headings of a Markdown file, without a language server")

focus(view)
for line, name in pairs({ [13] = "Use", [11] = "Linux", [3] = "Guide", [5] = "Install" }) do
  T.type(view, line .. "G")
  selected(outline, name)
end
T.pass("the selection follows the cursor, also at the start of a symbol's own line")

T.type(view, "1G")
selected(outline, "Guide")
focus(outline)
T.key(outline, "j", "j", "enter")
cursor(view, 9)
T.wait("focus on the editor", function() return T.focused() == view end)
T.key(view, "ctrl+o")
cursor(view, 1)
focus(outline)
T.key(outline, "h")
hides(outline, "Install")
T.key(outline, "l")
shows(outline, "Guide", "Install")
T.key(outline, "space", "q")
vim.wait(700)
T.equal(#T.blocks("nvim.outline"), 1, "Space q leaves the outline open")
T.pass("enter jumps and can be undone with ctrl+o, h and l fold")

for _ = 1, 2 do
  mouse(outline, "press", 6, 4)
  mouse(outline, "release", 6, 4)
end
cursor(view, 13)
T.wait("focus on the editor", function() return T.focused() == view end)
T.pass("a double click jumps too")

T.type(view, "Go")
T.type(view, "## Extra")
T.key(view, "escape")
shows(outline, "Use", "Extra")
T.pass("edits show up")

-- A language server inside Neovim.
T.lua([[
  local function at(line, col, last) return { start = { line = line, character = col }, ["end"] = { line = last or line, character = 99 } } end
  local function symbol(name, kind, line, col, last, children)
    return { name = name, kind = kind, range = at(line, 0, last), selectionRange = at(line, col), children = children }
  end
  local answer = {
    symbol("main", 12, 7, 5, 8),
    symbol("Cart", 23, 0, 5, 5, { symbol("items", 8, 1, 8), symbol("add", 6, 2, 7, 3), symbol("clear", 6, 4, 7) }),
  }
  vim.api.nvim_create_autocmd("BufReadPost", { pattern = "*.x", callback = function(ev)
    vim.lsp.start({ name = "fake", cmd = function(dispatchers)
      return {
        request = function(method, _, callback)
          callback(nil, method == "initialize" and { capabilities = { documentSymbolProvider = true } }
            or method == "textDocument/documentSymbol" and answer or nil)
          return true, 1
        end,
        notify = function(method) if method == "exit" then dispatchers.on_exit(0, 0) end end,
        is_closing = function() return false end, terminate = function() end,
      }
    end }, { bufnr = ev.buf })
  end })
]])
T.ex(view, "edit! shop.x")
shows(outline, "Cart", "add", "clear", "main")
hides(outline, "items")
T.type(view, "3G")
selected(outline, "add")
T.pass("a language server's symbols, without fields and variables")

T.cli("api", "call", "server.plugin_restart", '{"name":"rex.nvim"}')
vim.wait(700)
T.resize(outline, 41, 12)
T.wait("the outline to come back", function() return T.screen(outline):find("Cart", 1, true) end, 10000)
T.pass("the outline survives a plugin restart")

local pid = T.pid(view)
vim.uv.kill(pid, "sigkill")
T.wait("a new Neovim", function() local now = T.state(view).pid return now and now ~= pid end, 20000)
focus(view)
T.ex(view, "edit guide.md")
shows(outline, "Guide", "Install")
T.pass("and a crash of Neovim")

T.ex(view, "RexOutline")
T.wait("focus on the outline", function() return T.focused() == outline end)
T.equal(#T.blocks("nvim.outline"), 1, "One outline")
focus(view)
T.ex(view, "RexTab")
local other = T.new_block("nvim.view", { view })
local moved = open(other, { outline })
T.wait("one outline", function() return #T.blocks("nvim.outline") == 1 end)
shows(moved, "Guide", "Install")
focus(moved)
T.key(moved, "q")
T.wait("no outline", function() return #T.blocks("nvim.outline") == 0 end)
T.wait("focus on the editor", function() return T.focused() == other end)
T.pass("one outline, that comes along to other tabs")

moved = open(other)
T.ex(other, "qa!")
T.wait("all panes to close", function() return #T.blocks("rex.nvim") == 0 end)
T.pass("it closes with the project")
