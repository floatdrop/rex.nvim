-- Small UI client, run with nvim -l for its libuv and MessagePack libraries.
-- The editor is a separate, ordinary nvim --embed with the user's config.
local uv = vim.uv
local dir = vim.fn.fnamemodify(arg[0], ":p:h")
local screen = dofile(dir .. "/screen.lua")
local input = assert(uv.new_pipe(false))
local output = assert(uv.new_pipe(false))
assert(input:open(0))
assert(output:open(1))

local child, exit_code, ready, focused
local views, pending, replies = {}, {}, {}
local request_id = 0

local function send(data)
  output:write(vim.json.encode(data) .. "\n")
end

local function notify(method, ...)
  child:write(vim.mpack.encode({ 2, method, { ... } }))
end

local function request(method, args, reply)
  request_id = request_id + 1
  replies[request_id] = reply
  child:write(vim.mpack.encode({ 0, request_id, method, args }))
end

local function render()
  for id, view in pairs(views) do
    local frame = screen.render(id, view)
    if frame then
      local data = vim.json.encode(frame)
      if data ~= view.last then
        output:write(data .. "\n")
        view.last = data
      end
    end
  end
end

local scheduled = false
local function changed()
  if scheduled then return end
  scheduled = true
  vim.defer_fn(function()
    scheduled = false
    render()
  end, 8)
end

local special = {
  enter = "CR", backspace = "BS", delete = "Del", page_up = "PageUp", page_down = "PageDown",
}
local function feed(req)
  if req.text and req.text ~= "" then
    notify("nvim_input", (req.text:gsub("<", "<LT>")))
  else
    local key = special[req.key] or req.key:gsub("ctrl%+", "C-"):gsub("shift%+", "S-"):gsub("alt%+", "M-")
    notify("nvim_input", "<" .. key .. ">")
  end
end

local function mouse(view, event)
  if not view.state then return end
  local grid, row, col = screen.hit(view, event.x - 1, event.y - 1)
  if not grid then return end
  local button, action = event.button, event.kind
  if action == "wheel" then
    button = "wheel"
    if event.dy and event.dy ~= 0 then
      action = event.dy > 0 and "down" or "up"
    else
      action = (event.dx or 0) > 0 and "right" or "left"
    end
  elseif action == "move" then
    action = button and "drag" or "move"
    button = button or "move"
  end
  local mods = (event.mods or ""):gsub("ctrl", "C"):gsub("alt", "A"):gsub("shift", "S"):gsub("[^CAS]", "")
  notify("nvim_input_mouse", button, action, mods, grid, row, col)
end

local function dispatch(req, view)
  if req.key then
    feed(req)
  elseif req.mouse then
    mouse(view, req.mouse)
  elseif req.paste or req.data then
    local text = req.paste
    if req.data then
      local ok, decoded = pcall(vim.base64.decode, req.data)
      if not ok then return end
      text = decoded
    end
    if req.at then
      local point = { x = req.at.x + 1, y = req.at.y + 1, button = "left", kind = "press" }
      mouse(view, point)
      point.kind = "release"
      mouse(view, point)
    end
    notify("nvim_paste", text, true, -1)
  end
end

local function prepare(req)
  if req.attach then
    views[req.id] = { primary = req.primary, width = 80, height = 24 }
  end
  local view = views[req.id]
  if not view then return end
  if req.width or req.attach then
    view.width = req.width or view.width
    view.height = req.height or view.height
    if view.primary then
      notify("nvim_ui_try_resize", view.width, view.height)
      if not req.attach then return end
    else
      req.width, req.height = view.width, math.max(1, view.height - 1)
    end
  elseif req.close then
    views[req.id] = nil
    req.primary = view.primary
  elseif req.path and req.at and view.state then
    local _, _, _, target = screen.hit(view, req.at.x, req.at.y)
    req.target = target
  end
  return view
end

-- Neovim treats input as fast RPCs. Wait for a window change to complete
-- before sending the keys that belong to it, including during startup.
local busy
local function drain()
  if not ready or busy then return end
  while #pending > 0 do
    local req = table.remove(pending, 1)
    local view = prepare(req)
    local is_input = req.key or req.mouse or req.paste or req.data
    local needs_focus = (req.focus or is_input) and focused ~= req.id
    if view and (needs_focus or not (req.focus or is_input)) then
      busy = true
      local args = is_input and { id = req.id, focus = true } or req
      request("nvim_exec_lua", { "return rex_nvim_request(...)", { args } }, function(err)
        busy = false
        if err then
          send({ id = req.id, error = err[2] })
        elseif not req.close then
          if needs_focus or req.attach or req.path then focused = req.id end
          if is_input then dispatch(req, view) end
        end
        drain()
      end)
      return
    elseif view and is_input then
      dispatch(req, view)
    end
  end
end

local function enqueue(req)
  -- init.lua can ask for input before VimEnter. Show the startup grid and
  -- keep accepting keys even when a plugin is waiting at a blocking prompt.
  if not ready then
    if req.attach and req.primary then
      local view = prepare(req)
      view.state = { primary = true, active = true, grid = 1, starting = true }
    elseif views[req.id] then
      if req.width then prepare(req) end
      if req.key or req.paste or req.mouse then
        dispatch(req, views[req.id])
        return
      end
    end
  end
  pending[#pending + 1] = req
end

local function handle(msg)
  if msg[1] == 1 then
    local reply = replies[msg[2]]
    replies[msg[2]] = nil
    if reply then reply(msg[3] ~= vim.NIL and msg[3] or nil, msg[4]) end
    return
  end
  local event, args = msg[2], msg[3]
  if event == "redraw" then
    for _, batch in ipairs(args) do
      local apply = screen[batch[1]]
      if batch[1] == "flush" then
        changed()
      elseif apply then
        for i = 2, #batch do apply(unpack(batch[i])) end
      end
    end
  elseif event == "rex.ready" then
    ready = true
    drain()
  elseif event == "rex.state" then
    local id, state = unpack(args)
    if views[id] then
      views[id].state = state
      changed()
    end
  elseif event == "rex.close" then
    views[args[1]] = nil
    send({ id = args[1], close = true })
  elseif event == "rex.layout" then
    send({ id = args[1], layout = args[2] })
  end
end

local function decode_handle(_, bytes)
  return vim.mpack.decode(bytes)
end
local decode = vim.mpack.Unpacker({ ext = { [0] = decode_handle, [1] = decode_handle, [2] = decode_handle } })
local function read_rpc(err, bytes)
  assert(not err, err)
  if not bytes then return end
  local offset = 1
  while offset <= #bytes do
    local msg
    msg, offset = decode(bytes, offset)
    if msg then handle(msg) end
  end
end

local command = { vim.v.progpath, "--embed", "--cmd", "let g:rex_nvim = v:true" }
if arg[1] == "clean" then vim.list_extend(command, { "--clean", "-n", "-i", "NONE" }) end
vim.list_extend(command, { "-c", "lua dofile(vim.env.REX_NVIM_CLIENT)" })
child = vim.system(command, {
  env = { REX_NVIM_CLIENT = dir .. "/client.lua", NVIM = false },
  stdin = true, stdout = vim.schedule_wrap(read_rpc),
  stderr = function(_, bytes) if bytes then io.stderr:write(bytes) end end,
}, function(result) exit_code = result.code end)

-- Rex panes and tabs already represent the buffers. Externalizing the
-- tabline keeps bufferline.nvim from drawing a second set of tabs.
notify("nvim_ui_attach", 80, 24, { ext_multigrid = true, ext_tabline = true, rgb = true })
local partial = ""
input:read_start(vim.schedule_wrap(function(err, bytes)
  assert(not err, err)
  if not bytes then
    child:write(nil)
    return
  end
  local lines = vim.split(partial .. bytes, "\n", { plain = true })
  partial = table.remove(lines)
  for _, line in ipairs(lines) do
    enqueue(vim.json.decode(line))
  end
  drain()
end))
while not exit_code do vim.wait(1000, function() return exit_code end, 20) end
os.exit(exit_code)
