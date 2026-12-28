# For ~/.zshrc or ~/.bashrc: . ~/.config/rex/rex_nvim/nvim.sh
# In a Rex terminal, "nvim", "nvim FILE" and "nvim FOLDER" open the project in
# rex.nvim. With other arguments, in a pipe, or outside Rex it is plain Neovim.
# Programs that start nvim themselves, such as git commit, do not see this.
nvim() {
  if [ -n "${REX_BLOCK-}" ] && [ -z "${NVIM-}" ] && [ $# -le 1 ] && [ "${1#[-+]}" = "${1-}" ] && [ -t 0 ] && [ -t 1 ]; then
    case "${1-}" in
      /*) rex do -b "$REX_BLOCK" open_project path="$1" ;;
      *) rex do -b "$REX_BLOCK" open_project path="$PWD/${1-}" ;;
    esac > /dev/null || command nvim "$@"
  else
    command nvim "$@"
  fi
}
