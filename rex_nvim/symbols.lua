-- The symbols of the file being edited, for the outline pane. They come from
-- the language server, or from tree-sitter if there is none.
local api, lsp, ts = vim.api, vim.lsp, vim.treesitter
local method = "textDocument/documentSymbol"

-- What the "locals" queries of nvim-treesitter call a definition. They also
-- name every variable, which is of no use here.
local definitions = {
  ["function"] = "Function", macro = "Function", method = "Method", type = "Class", class = "Class", struct = "Struct",
  enum = "Enum", interface = "Interface", namespace = "Namespace", heading = "Heading",
}
local queries = { markdown = ts.query.parse("markdown", [[
  (atx_heading heading_content: (_) @local.definition.heading)
  (setext_heading heading_content: (_) @local.definition.heading)
]]) }

-- Not vim.treesitter.query.get: it remembers that there was no query, also when
-- one is installed later.
local function query_for(language)
  if queries[language] then return queries[language] end
  local files = ts.query.get_files(language, "locals")
  -- nvim-treesitter installs no queries for the languages that Neovim has.
  if #files == 0 then files = api.nvim_get_runtime_file("runtime/queries/" .. language .. "/locals.scm", false) end
  local text = {}
  for _, file in ipairs(files) do vim.list_extend(text, vim.fn.readfile(file)) end
  local ok, query = pcall(ts.query.parse, language, table.concat(text, "\n"))
  if #files > 0 and ok then queries[language] = query end
  return queries[language]
end

-- Put items that lie inside others below them.
local function nest(items)
  table.sort(items, function(a, b)
    if a.first ~= b.first then return a.first < b.first end
    if a.last ~= b.last then return a.last > b.last end
    return a.col < b.col
  end)
  local parents = {}
  for _, item in ipairs(items) do
    while #parents > 0 do
      local parent = parents[#parents]
      if item.last <= parent.last and (item.first > parent.first or item.last < parent.last) then break end
      table.remove(parents)
    end
    item.depth = #parents
    parents[#parents + 1] = item
  end
  return items
end

local function from_treesitter(buf)
  local ok, parser = pcall(ts.get_parser, buf, nil, { error = false })
  if not ok or not parser then return {} end
  local query = query_for(parser:lang())
  if not query then return {} end
  local root, items, seen = parser:parse()[1]:root(), {}, {}
  for capture, node in query:iter_captures(root, buf) do
    local kind = definitions[query.captures[capture]:match("^local%.definition%.([%w_]+)")]
    local line, col = node:start()
    if kind and not seen[line .. ":" .. col] then
      seen[line .. ":" .. col] = true
      -- The capture is only the name. Its definition is the largest node that
      -- starts on the same line.
      local whole, parent = node, node:parent()
      while parent and not parent:equal(root) and parent:start() == line do whole, parent = parent, parent:parent() end
      local last, last_col = whole:end_()
      items[#items + 1] = {
        name = vim.trim((ts.get_node_text(node, buf):gsub("%s+", " "))), kind = kind,
        first = line + 1, last = math.max(line, last_col == 0 and last - 1 or last) + 1, line = line + 1, col = col,
      }
    end
  end
  return nest(items)
end

local function from_server(buf, result, encoding)
  local items, flat = {}, false
  local function add(symbols, depth)
    table.sort(symbols, function(a, b)
      local x, y = (a.range or a.location.range).start, (b.range or b.location.range).start
      if x.line ~= y.line then return x.line < y.line end
      return x.character < y.character
    end)
    for _, symbol in ipairs(symbols) do
      local range = symbol.range or symbol.location.range
      local start = (symbol.selectionRange or range).start
      local text = api.nvim_buf_get_lines(buf, start.line, start.line + 1, false)[1] or ""
      flat = flat or not symbol.range
      items[#items + 1] = {
        name = vim.trim((symbol.name:gsub("%s+", " "))), kind = lsp.protocol.SymbolKind[symbol.kind] or "", depth = depth,
        first = range.start.line + 1, last = range["end"].line + 1, line = start.line + 1,
        col = vim.str_byteindex(text, encoding, start.character, false),
      }
      if type(symbol.children) == "table" then add(symbol.children, depth + 1) end
    end
  end
  add(result, 0)
  return flat and nest(items) or items
end

--- options.send(data) reaches the outline, options.buffer() is the buffer being
--- edited, and options.show(buf) goes to a pane with that buffer.
return function(options)
  local timer, sequence, watching, sent = assert(vim.uv.new_timer()), 0, false, nil

  local function publish(buf, symbols)
    local data = { buffer = buf, symbols = symbols }
    if vim.deep_equal(data, sent) then return end
    sent = data
    options.send({ outline = data })
  end

  local function collect()
    local buf = watching and options.buffer()
    if not buf then return end
    sequence = sequence + 1
    local current = sequence
    local client = lsp.get_clients({ bufnr = buf, method = method })[1]
    if not client then return publish(buf, from_treesitter(buf)) end
    client:request(method, { textDocument = lsp.util.make_text_document_params(buf) }, function(err, result)
      if current ~= sequence or not api.nvim_buf_is_valid(buf) then return end
      -- Servers refuse while the file changes. What is on screen is better then.
      if err and sent and sent.buffer == buf then return end
      local found = not err and type(result) == "table" and #result > 0
      publish(buf, found and from_server(buf, result, client.offset_encoding) or from_treesitter(buf))
    end, buf)
  end

  local group = api.nvim_create_augroup("RexSymbols", { clear = true })
  local function later()
    if watching then timer:start(200, 0, vim.schedule_wrap(collect)) end
  end
  api.nvim_create_autocmd({
    "BufEnter", "BufWritePost", "FileType", "InsertLeave", "LspAttach", "LspDetach", "TextChanged", "WinEnter",
  }, { group = group, callback = later })
  -- The configuration has installed a parser.
  api.nvim_create_autocmd("User", { group = group, pattern = "RexParser", callback = later })

  return function(request)
    local target = request.go
    if not target then
      watching, sent = request.watch, nil
      return collect()
    end
    if not api.nvim_buf_is_valid(target.buffer) or not options.show(target.buffer) then return end
    vim.cmd("normal! m'")
    pcall(api.nvim_win_set_cursor, 0, { target.line, target.col })
    vim.cmd("normal! zvzz")
  end
end
