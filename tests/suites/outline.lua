local T = ...
T.write(T.root .. "/guide.md", { "# Guide", "", "Intro", "", "## Install", "", "Steps", "", "### Linux", "", "apt", "", "## Use", "", "Run it", "", "### Linux", "", "ls" })
T.write(T.root .. "/shop.x", { "type Cart", "  field items", "  func add", "    var é, total", "  func clear", "end", "", "func main", "end" })
local tab = T.open()
local view, tree = tab.view, tab.tree
T.ex(view, "edit guide.md")
T.wait("the file", function() return T.state(view).path == T.root .. "/guide.md" end)

local function open(from, known)
  T.ex(from, "RexOutline")
  return T.new_block("nvim.outline", known or {}, 40, 12)
end
local function names(id)
  return table.concat(vim.tbl_map(function(row) return ("  "):rep(row.depth) .. row.name end, T.state(id).rows), "|")
end
local function shows(id, expected)
  T.wait(expected, function() return names(id) == expected or names(id):gsub("^", "is ") and nil end)
end
local function selected(id, name)
  T.wait(name .. " to be selected", function()
    local state = T.state(id)
    return state.rows[state.selected].name == name
  end)
end
local function cursor(id, line, column)
  T.wait("line " .. line, function() return vim.deep_equal(T.state(id).cursor, { line, column }) end)
end
local function split(id)
  local parent
  local function find(node, above)
    if type(node) ~= "table" then return end
    if node.block_id == id then parent = parent or above end
    -- "blocks" lists the same panes again, without their places.
    for key, child in pairs(node) do if key ~= "blocks" then find(child, node) end end
  end
  find(T.view())
  return vim.json.encode(parent)
end

local outline = open(view)
T.equal(T.title(outline), "\u{eb5b} Outline", "The title of the outline")
shows(outline, "Guide|  Install|    Linux|  Use|    Linux")
assert(T.focused() == outline, "The outline has the focus")
T.pass("headings of a Markdown file, without a language server")

T.focus(view)
T.type(view, "11G")
selected(outline, "Linux")
T.type(view, "3G")
selected(outline, "Guide")
T.pass("the selection follows the cursor")

T.focus(outline)
T.key(outline, "j", "j", "enter")
cursor(view, 9, 4)
T.wait("focus on the editor", function() return T.focused() == view end)
T.key(view, "ctrl+o")
cursor(view, 3, 0)
T.focus(outline)
T.key(outline, "j", "j", "j", "h", "h")
shows(outline, "Guide|  Install|    Linux|  Use")
T.key(outline, "h", "h")
shows(outline, "Guide")
T.key(outline, "l", "j", "j", "j", "l")
shows(outline, "Guide|  Install|    Linux|  Use|    Linux")
T.key(outline, "esc")
T.wait("focus on the editor", function() return T.focused() == view end)
T.pass("enter jumps and can be undone with ctrl+o, h and l fold, escape goes back")

T.cli("api", "call", "-s", T.sid, "block.event", vim.json.encode({ block_id = outline,
  event = { type = "mouse", payload = { action = "press", button = "left", x = 6, y = 3 } } }))
T.cli("api", "call", "-s", T.sid, "block.event", vim.json.encode({ block_id = outline,
  event = { type = "mouse", payload = { action = "release", button = "left", x = 6, y = 3 } } }))
cursor(view, 13, 3)
T.pass("a click jumps too")

T.type(view, "Go")
T.type(view, "## Extra")
T.key(view, "escape")
shows(outline, "Guide|  Install|    Linux|  Use|    Linux|  Extra")
T.pass("edits show up")

-- A language server inside Neovim. Columns count UTF-16 units, so the one after
-- "é" differs from Neovim's.
T.lua([[
  local function at(line, col, last) return { start = { line = line, character = col }, ["end"] = { line = last or line, character = 99 } } end
  local function symbol(name, kind, line, col, last, children)
    return { name = name, kind = kind, range = at(line, 0, last), selectionRange = at(line, col), children = children }
  end
  local answer = {
    symbol("main", 12, 7, 5, 8),
    symbol("Cart", 23, 0, 5, 5, {
      symbol("items", 8, 1, 8), symbol("add", 6, 2, 7, 3, { symbol("total", 13, 3, 11) }), symbol("clear", 6, 4, 7),
    }),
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
shows(outline, "Cart|  add|  clear|main")
T.focus(outline)
T.key(outline, "a")
shows(outline, "Cart|  items|  add|    total|  clear|main")
T.key(outline, "j", "j", "j", "enter")
cursor(view, 4, 12)
T.key(outline, "a")
shows(outline, "Cart|  add|  clear|main")
selected(outline, "add")
T.pass("a language server's symbols, without fields and variables unless asked")

T.cli("api", "call", "server.plugin_restart", '{"name":"rex.nvim"}')
T.wait("the outline to come back", function() return names(outline) == "Cart|  add|  clear|main" end, 10000)
T.pass("the outline survives a plugin restart")

local below = split(outline)
assert(below:find(tree, 1, true) and not below:find(view, 1, true), "The outline is under the tree: " .. below)
T.focus(view)
T.ex(view, "RexOutline")
T.wait("focus on the outline", function() return T.focused() == outline end)
T.equal(#T.blocks("nvim.outline"), 1, "One outline")
T.focus(view)
T.ex(view, "RexTab")
local other = T.new_block("nvim.view", { view })
local moved = open(other, { outline })
T.wait("one outline", function() return #T.blocks("nvim.outline") == 1 end)
shows(moved, "Cart|  add|  clear|main")
T.key(moved, "q")
T.wait("no outline", function() return #T.blocks("nvim.outline") == 0 end)
T.wait("focus on the editor", function() return T.focused() == other end)
T.pass("one outline, under the tree or beside the editor, that comes along to other tabs")

moved = open(other)
T.ex(other, "qa!")
T.wait("all panes to close", function() return #T.blocks("rex.nvim") == 0 end)
T.pass("it closes with the project")
