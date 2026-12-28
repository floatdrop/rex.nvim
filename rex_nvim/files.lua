-- Project files, on the editor's side: Neovim knows which buffers a rename
-- affects, can tell language servers, and keeps running for watching.
local api, fn, uv = vim.api, vim.fn, vim.uv

return function(send)
  local root = uv.fs_realpath(uv.cwd()) or uv.cwd()
  local watchers = {}

  -- Git ----------------------------------------------------------------------

  local toplevel, running, again
  local function parse(output)
    local status, entries, i = {}, vim.split(output, "\0", { plain = true, trimempty = true }), 1
    while i <= #entries do
      local code, path = entries[i]:sub(1, 2), entries[i]:sub(4):gsub("/$", "")
      if code:find("[RC]") then i = i + 1 end -- followed by the original name
      local kind = code == "!!" and "ignored" or code == "??" and "added" or code:find("U") and "error"
        or code:find("D") and "removed" or code:find("A") and "added" or "changed"
      path = toplevel .. "/" .. path
      status[path] = kind
      if kind ~= "ignored" then
        for parent in vim.fs.parents(path) do
          if #parent < #root then break end
          status[parent] = status[parent] == "error" and "error" or kind == "error" and "error" or "changed"
        end
      end
      i = i + 1
    end
    return status
  end

  local function git()
    if running then again = true return end
    running = true
    vim.system({ "git", "-C", root, "rev-parse", "--show-toplevel" }, { text = true }, function(top)
      if top.code ~= 0 then running = false return end
      toplevel = vim.trim(top.stdout)
      vim.system({ "git", "-C", root, "--no-optional-locks", "status", "--porcelain=v1", "-z", "--ignored" }, {},
        vim.schedule_wrap(function(result)
          running = false
          if result.code == 0 then
            local status = parse(result.stdout)
            send({ tree = true, git = next(status) and status or vim.empty_dict() })
          end
          if again then again = false git() end
        end))
    end)
  end

  -- Watching -----------------------------------------------------------------

  local timer = assert(uv.new_timer())
  local function refresh()
    timer:start(120, 0, vim.schedule_wrap(function()
      send({ tree = true, changed = true })
      git()
      vim.cmd("silent! checktime")
    end))
  end

  -- One watcher per visible folder: recursive watching is not portable.
  local function watch(dirs)
    local wanted = { [root .. "/.git"] = true }
    for _, dir in ipairs(dirs) do wanted[dir] = true end
    for dir, watcher in pairs(watchers) do
      if not wanted[dir] then watcher:close() watchers[dir] = nil end
    end
    for dir in pairs(wanted) do
      if not watchers[dir] then
        local watcher = assert(uv.new_fs_event())
        local ok = watcher:start(dir, {}, function(_, name)
          -- Git takes its lock to answer the status we ask for.
          if not (name and name:match("%.lock$")) then refresh() end
        end)
        if ok then watchers[dir] = watcher else watcher:close() end
      end
    end
    git()
  end

  -- Operations ---------------------------------------------------------------

  local function exists(path) return uv.fs_lstat(path) ~= nil end
  local function inside(path, folder) return path == folder or vim.startswith(path, folder .. "/") end

  local function buffers(path)
    return vim.tbl_filter(function(buf)
      return api.nvim_buf_is_loaded(buf) and inside(api.nvim_buf_get_name(buf), path)
    end, api.nvim_list_bufs())
  end

  local function language_servers(method, from, to)
    local params = { files = { { oldUri = vim.uri_from_fname(from), newUri = vim.uri_from_fname(to) } } }
    for _, client in ipairs(vim.lsp.get_clients()) do
      if client:supports_method("workspace/" .. method) then
        if method == "willRenameFiles" then
          local reply = client:request_sync("workspace/willRenameFiles", params, 2000)
          if reply and reply.result then vim.lsp.util.apply_workspace_edit(reply.result, client.offset_encoding) end
        else
          client:notify("workspace/" .. method, params)
        end
      end
    end
  end

  local function move(from, to)
    if from == to then return to end
    if inside(to, from) then return nil, "A folder cannot move into itself" end
    if exists(to) then return nil, "Exists: " .. vim.fs.basename(to) end
    local open = buffers(from)
    for _, buf in ipairs(open) do
      if vim.bo[buf].modified then return nil, "Save " .. vim.fs.basename(api.nvim_buf_get_name(buf)) .. " first" end
    end
    language_servers("willRenameFiles", from, to)
    fn.mkdir(vim.fs.dirname(to), "p")
    local ok, err = uv.fs_rename(from, to)
    if not ok then return nil, err end
    for _, buf in ipairs(open) do
      local name = api.nvim_buf_get_name(buf)
      api.nvim_buf_set_name(buf, to .. name:sub(#from + 1))
      -- Reloading ties the buffer to the new file. Undo history is kept.
      api.nvim_buf_call(buf, function() vim.cmd("silent! edit") end)
      local stale = fn.bufnr("^" .. fn.escape(name, "\\*?[]{}.^$~") .. "$")
      if stale > 0 and stale ~= buf then pcall(api.nvim_buf_delete, stale, { force = true }) end
    end
    language_servers("didRenameFiles", from, to)
    return to
  end

  local function create(path)
    if exists(path) then return nil, "Exists: " .. vim.fs.basename(path) end
    local folder = path:sub(-1) == "/"
    fn.mkdir(folder and path or vim.fs.dirname(path), "p")
    if folder then return (path:gsub("/$", "")) end
    local file, err = uv.fs_open(path, "wx", tonumber("644", 8))
    if not file then return nil, err end
    uv.fs_close(file)
    return path
  end

  -- Set vim.g.rex_trash to another command, or to false to have none.
  local function trash(path)
    local command = vim.g.rex_trash
    if command == false then return end
    return command and { command, path } or fn.executable("trash") == 1 and { "trash", path }
      or fn.executable("gio") == 1 and { "gio", "trash", path } or nil
  end

  local function delete(path, reply)
    local function done(result)
      if result.code ~= 0 then return reply(nil, vim.trim(result.stderr ~= "" and result.stderr or "Delete failed")) end
      for _, buf in ipairs(buffers(path)) do
        if not vim.bo[buf].modified then pcall(api.nvim_buf_delete, buf, {}) end
      end
      reply(vim.fs.dirname(path))
    end
    vim.system(trash(path) or { "rm", "-rf", "--", path }, { text = true }, vim.schedule_wrap(done))
  end

  -- cp runs outside Neovim, so a large folder does not block typing.
  local function copy(sources, folder, reply)
    local first, failed
    local function step(i)
      local source = sources[i]
      if not source then return reply(first, failed) end
      local name = vim.fs.basename(source)
      local target = folder .. "/" .. name
      if exists(target) then
        failed = failed or "Exists: " .. name
        return step(i + 1)
      end
      if inside(folder, source) then
        failed = failed or "A folder cannot be copied into itself"
        return step(i + 1)
      end
      vim.system({ "cp", "-Rn", source, target }, { text = true }, vim.schedule_wrap(function(result)
        if result.code == 0 then first = first or target else failed = failed or vim.trim(result.stderr) end
        step(i + 1)
      end))
    end
    step(1)
  end

  api.nvim_create_autocmd("BufWritePost", { callback = refresh })

  return function(id, req)
    local function reply(path, err)
      send({ id = id, tree = true, reveal = path, error = err or vim.NIL })
      git()
    end
    if req.watch then return watch(req.watch) end
    if req.op == "move" then reply(move(req.from, req.to))
    elseif req.op == "create" then reply(create(req.path))
    elseif req.op == "delete" then
      -- Without a trash there is no way back, so the tree asks once more.
      if not req.forever and not trash(req.path) then return send({ id = id, tree = true, forever = req.path }) end
      delete(req.path, reply)
    elseif req.op == "copy" then copy(req.paths, req.folder, reply) end
  end
end
