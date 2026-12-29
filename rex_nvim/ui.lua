-- Bridge between a project's Neovim and its Rex blocks, run with nvim -l for
-- libuv and MessagePack. It holds no state worth keeping: when it goes away,
-- the editor stays, and the next bridge picks up the same windows.
local uv = vim.uv
local dir = vim.fn.fnamemodify(arg[0], ":p:h")
local screen = dofile(dir .. "/screen.lua")
local root, kind = arg[1], arg[2]
local input, output = assert(uv.new_pipe(false)), assert(uv.new_pipe(false))
assert(input:open(0))
assert(output:open(1))

local daemon = dofile(dir .. "/daemon.lua")
local editor, failure = daemon.connect(root, kind, arg[4], arg[5])
if not editor then
  io.stderr:write(failure)
  os.exit(1)
end

local exit_code, ready, focused, busy, detached, channel, unanswered, drawn
local views, pending, replies = {}, {}, {}
local request_id = 0

local function send(data)
  output:write(vim.json.encode(data) .. "\n")
end

local function notify(method, ...)
  editor:write(vim.mpack.encode({ 2, method, { ... } }))
end

local function request(method, args, reply)
  request_id = request_id + 1
  replies[request_id] = reply
  editor:write(vim.mpack.encode({ 0, request_id, method, args }))
end

local function render()
  for id, view in pairs(views) do
    local frame = screen.render(id, view)
    if frame then
      local data = vim.json.encode(frame)
      if data ~= view.last then
        output:write(data .. "\n")
        view.last, drawn = data, true
      end
    end
  end
end

-- Give the last row back to the status line once a message has been read.
local fade, shown = assert(uv.new_timer()), nil
local function fade_message()
  local text = screen.message()
  if text == shown then return end
  shown = text
  fade:stop()
  if not text then return end
  fade:start(4000, 0, vim.schedule_wrap(function()
    request("nvim_exec_lua", { "require('rex_nvim').clear_message()", {} })
  end))
end

-- Neovim drops a resize that arrives at a bad moment, such as during a prompt.
-- Compare its real size with the focused pane and ask again.
local checking, retries = false, 0
local function check_size()
  local view = views[focused]
  local width, height = screen.size()
  if not view or not width or width == view.width and height == view.height then
    retries = 0
    return
  end
  if checking or retries >= 5 then return end
  checking = true
  vim.defer_fn(function()
    checking = false
    local target = views[focused]
    width, height = screen.size()
    if target and (width ~= target.width or height ~= target.height) then
      retries = retries + 1
      notify("nvim_ui_try_resize", target.width, target.height)
    end
    check_size()
  end, 150)
end

local scheduled = false
local function changed()
  if scheduled then return end
  scheduled = true
  vim.defer_fn(function()
    scheduled = false
    check_size()
    fade_message()
    render()
  end, 4)
end

-- Floats, messages and the command line are laid out on Neovim's global
-- screen. Keeping it the size of the focused pane makes them fit that pane.
local global = {}
local function fit(view)
  if not view or global.width == view.width and global.height == view.height then return end
  global.width, global.height, retries = view.width, view.height, 0
  notify("nvim_ui_try_resize", view.width, view.height)
end

local names = {
  enter = "CR", backspace = "BS", delete = "Del", page_up = "PageUp", page_down = "PageDown",
  escape = "Esc", ["<"] = "lt",
}
local modifiers = { ctrl = "C", shift = "S", alt = "M", super = "D", cmd = "D" }
local function feed(req)
  if req.text and req.text ~= "" then
    notify("nvim_input", (req.text:gsub("<", "<LT>")))
    return
  end
  local prefix, key = "", req.key
  while true do
    local modifier, rest = key:match("^(%a+)%+(.+)$")
    if not modifiers[modifier] then break end
    prefix, key = prefix .. modifiers[modifier] .. "-", rest
  end
  notify("nvim_input", "<" .. prefix .. (names[key] or key) .. ">")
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
  elseif req.paste then
    notify("nvim_paste", req.paste, true, -1)
  end
end

local function call(req, reply)
  request("nvim_exec_lua", { "return require('rex_nvim').request(...)", { channel, req } }, reply)
end

-- Neovim treats input as fast RPCs. Wait for a window change to complete
-- before sending the keys that belong to it.
local function drain()
  while ready and not busy and #pending > 0 do
    local req = table.remove(pending, 1)
    if req.attach then
      views[req.id] = { width = req.width or 80, height = req.height or 24 }
      req.width, req.height = views[req.id].width, views[req.id].height
    end
    local view = views[req.id]
    if req.width and view then
      view.width, view.height = req.width, req.height
      if focused == req.id then fit(view) end
    end
    local is_input = req.key or req.mouse or req.paste
    local refocus = (req.focus or is_input) and focused ~= req.id
    if is_input and view and not refocus then
      dispatch(req, view)
    elseif req.global or view and (refocus or not (req.focus or is_input)) then
      if req.close then views[req.id] = nil end
      busy = true
      call(is_input and { id = req.id, focus = true, input = true } or req, function(err, now_active)
        busy = false
        if err then
          if view then send({ id = req.id, error = err[2] }) end
        elseif view and not req.close then
          if refocus or req.attach or req.path then
            focused = views[now_active] and now_active or req.id
            fit(views[focused])
          end
          if req.layer then call({ id = req.id, start = true }, function() end) end
          if is_input then dispatch(req, view) end
        end
        drain()
      end)
    end
  end
end

-- At a "Press ENTER" prompt Neovim answers no request, so a pending one would
-- hold back the very key that ends the prompt. Asking for the mode always works.
local probing = false
local function unblock()
  if probing or not busy then return end
  probing = true
  request("nvim_get_mode", {}, function(_, state)
    probing = false
    if not busy or type(state) ~= "table" or not state.blocking then return end
    local rest = {}
    for _, req in ipairs(pending) do
      if views[req.id] and (req.key or req.paste) then dispatch(req, views[req.id]) else rest[#rest + 1] = req end
    end
    pending = rest
  end)
end

local function enqueue(req)
  if not req.close then
    pending[#pending + 1] = req
    return
  end
  -- Rex also closes blocks while it restarts the plugin, and then closes our
  -- input. Only a close that is not followed by that belongs to the user.
  vim.defer_fn(function()
    if detached then return end
    pending[#pending + 1] = req
    drain()
  end, 250)
end

local events = {}

function events.ready()
  if ready then return end
  ready = true
  -- Not earlier: with a screen attached, output from a starting Neovim, such
  -- as plugin downloads, would wait for someone to press Enter.
  notify("nvim_ui_attach", 80, 24, { ext_multigrid = true, ext_tabline = true, rgb = true })
  drain()
  if unanswered then request("nvim_exec_lua", { "require('rex_nvim').unanswered()", {} }) end
end

function events.state(id, state)
  local view = views[id]
  if not view then return end
  view.state = state
  if state.active and focused ~= id then
    focused = id
    fit(view)
  elseif not state.active and focused == id then
    -- Another tab or session shows the same Neovim and has the focus now. The
    -- next key here must take it back first, or it would go to that file.
    focused = nil
  end
  changed()
end

function events.close(id)
  views[id] = nil
  send({ id = id, close = true })
end

function events.send(data) send(data) end
function events.quit() exit_code = 0 end

local function handle(msg)
  if msg[1] == 1 then
    local reply = replies[msg[2]]
    replies[msg[2]] = nil
    if reply then reply(msg[3] ~= vim.NIL and msg[3] or nil, msg[4]) end
  elseif msg[1] == 2 and msg[2] == "redraw" then
    for _, batch in ipairs(msg[3]) do
      local apply = screen.events[batch[1]]
      if batch[1] == "flush" then
        changed()
      elseif apply then
        for i = 2, #batch do apply(unpack(batch[i])) end
      end
    end
  elseif msg[1] == 2 then
    local event = events[msg[2]:match("^rex%.(.+)$")]
    if event then event(unpack(msg[3])) end
  end
end

local function decode_handle(_, bytes)
  return vim.mpack.decode(bytes)
end
local decode = vim.mpack.Unpacker({ ext = { [0] = decode_handle, [1] = decode_handle, [2] = decode_handle } })
editor:read_start(vim.schedule_wrap(function(err, bytes)
  if err or not bytes then
    -- Anything but :qa is a crash. The plugin starts a new bridge, which
    -- starts a new editor, which recovers unsaved text from its swap files.
    if not ready and not exit_code then io.stderr:write(daemon.failure(root, kind)) end
    exit_code = exit_code or 3
    return
  end
  local offset = 1
  while offset <= #bytes do
    local msg
    msg, offset = decode(bytes, offset)
    if msg then handle(msg) end
  end
end))

request("nvim_get_api_info", {}, function(_, info)
  channel = info[1]
  -- For Neovim to find out whether its panes were closed or Rex restarts.
  local info = {
    session = arg[3], editor = arg[4], server = vim.env.REX_SERVER, rex = vim.env.REX_NVIM_REX,
    clean = kind == "clean",
  }
  local function connect()
    request("nvim_exec_lua", { "return require('rex_nvim').connect(...)", { channel, info } }, function(err, done)
      if err then vim.defer_fn(connect, 50) elseif done then events.ready() end
    end)
  end
  connect()
end)

-- A configuration can ask something while it starts, or print so much that Neovim
-- waits for Enter. Nobody sees that before the first pane is drawn, and Neovim
-- would wait forever, so go on without an answer.
local function dismiss()
  if drawn or exit_code then return end
  request("nvim_get_mode", {}, function(_, state)
    local mode = type(state) == "table" and state.mode or ""
    local question = mode == "c" and not ready
    if not drawn and (question or mode:match("^r")) then
      unanswered = unanswered or question
      notify("nvim_input", "<Esc>")
    end
    vim.defer_fn(dismiss, 300)
  end)
end
vim.defer_fn(dismiss, 300)

local partial = ""
input:read_start(vim.schedule_wrap(function(err, bytes)
  if err or not bytes then
    detached, exit_code = true, exit_code or 0
    return
  end
  local lines = vim.split(partial .. bytes, "\n", { plain = true })
  partial = table.remove(lines)
  for _, line in ipairs(lines) do enqueue(vim.json.decode(line)) end
  drain()
  unblock()
end))
while not exit_code do vim.wait(1000, function() return exit_code end, 20) end
os.exit(exit_code)
