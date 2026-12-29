# For ~/.zshrc or ~/.bashrc: . ~/.config/rex/rex_nvim/nvim.sh
# In a Rex terminal, "nvim", "nvim FILE" and "nvim FOLDER" open the project
# in this pane. With other arguments, in a pipe, or outside Rex it is plain Neovim.
# Programs that start nvim themselves, such as git commit, do not see this.
nvim() {
  local file=${1-}
  if [ -n "${REX_BLOCK-}" ] && [ -z "${NVIM-}" ] && [ $# -le 1 ] && [ "${file#[-+]}" = "$file" ] && [ -t 0 ] && [ -t 1 ]; then
    case "$file" in /*) ;; *) file=$PWD/$file ;; esac
    rex do -b "$REX_BLOCK" - same_tab=true path="$file" <<'LUA' && return
local project = assert(rex.invoke("open_project", rex.args))
-- Let the app size the panes. Rex can keep closed panes alive for undo,
-- so wait for our shell to be placed again, not for the editor to exit.
rex.session.disown_block {}
local function parked()
  local list = rex.session.list_blocks {}
  for _, block in ipairs(list and list.blocks or {}) do
    if block.block_id == project.shell then return block.placement == "detached" end
  end
end
while parked() do rex.wait("session_view_changed") end
local unsaved = rex.invoke("unsaved_files", { root = project.root })
if unsaved and unsaved.files ~= "" then
  print("Unsaved changes in " .. unsaved.files .. " are kept. Run nvim to go back to them.")
end
LUA
  fi
  command nvim "$@"
}
