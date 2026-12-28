-- Run with rex do -s SESSION -b BLOCK ./open.lua root="$PWD".
local path = assert(rex.args.root, "Pass root=/path/to/project")
local root = assert(rex.fs.realpath(path))
local info = assert(rex.fs.stat(root))
assert(info.kind == "directory", "Expected a project directory")

local editor = assert(rex.session.new_block {
  flavor = "dev.floatdrop.rex.nvim.editor",
  options = { root = root, session_id = rex.session_id, clean = rex.args.clean == true },
})
local result, err = rex.session.new_window {
  window_label = "rex.nvim",
  layout = rex.layout.horizontal(0.23,
    rex.layout.block {
      flavor = "dev.floatdrop.rex.nvim.tree",
      options = { root = root, session_id = rex.session_id, editor_id = editor.block_id },
    },
    rex.layout.block {
      flavor = "dev.floatdrop.rex.nvim.view",
      options = { editor_id = editor.block_id, primary = true },
    }),
}
if not result then
  rex.call("block.close", { session_id = rex.session_id, block_id = editor.block_id })
  error(err)
end
return result
