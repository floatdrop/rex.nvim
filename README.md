# rex.nvim

An IDE that runs inside [Rex](https://www.superlogical.com/rex/). Neovim edits the text, and the file tree, splits, tabs, search popups and terminals are all Rex panes.

![The project tree, the outline, a Go file with completion, and passing tests in a Rex terminal](assets/editor.png)

- **Every split is a Rex pane.** `:vsplit`, `:help` and `:tabedit` open Rex panes and tabs, also when a plugin calls them.
- **[Neo-tree](https://github.com/nvim-neo-tree/neo-tree.nvim) runs in a tiled pane.** Browse and manage files without leaving Neovim. Open files and search results in the active editor split.
- **Restarts lose nothing.** Unsaved text and undo history survive a restart of the plugin or the Rex server.
- **It looks like Rex.** Colors come from your Rex theme and change with it, also between light and dark. Titles of panes show an icon for the type of file.
- **It comes configured.** Search, completion, language servers, formatting and git work right away. Your own `~/.config/nvim` is neither read nor changed.

| Search in the project | Git with lazygit |
| --- | --- |
| ![Search results with a preview in a floating pane](assets/search.png) | ![Lazygit in a floating pane](assets/lazygit.png) |

*These are real panes, captured with `rex capture` and drawn without the app's window.*

## Install

You need Neovim 0.12 or 0.13, `git`, `rg` and Rex Server 1.1.0-preview.4 or later.

```sh
git clone https://github.com/floatdrop/rex.nvim ~/.config/rex/rex_nvim
echo 'require("rex_nvim")()' >> ~/.config/rex/init.lua
echo '. ~/.config/rex/rex_nvim/nvim.sh' >> ~/.zshrc   # or ~/.bashrc
rex config reload
```

Open a new Rex terminal, go to a project and type `nvim`. The first start downloads the plugins, which usually takes 10 to 20 seconds. The pane lists what is still missing.

### Update

```sh
git -C ~/.config/rex/rex_nvim pull
rex config reload
```

Open a new shell or run `. ~/.config/rex/rex_nvim/nvim.sh` in an existing one. For each open project, save your work, quit with `:qa` and reopen it so its Neovim runs the new version. To update the Neovim plugins, run `:lua vim.pack.update()` and confirm with `:write`.

## Use

`nvim`, `nvim FILE` and `nvim FOLDER` replace the current shell pane with a tiled tree and editor. Other panes stay where they are. Use `:q` to close a split. Closing the last editor pane puts the same shell back in its place, with its working directory and variables intact.

If the project is already open elsewhere, you get a separate view of the same Neovim. Edits are shared. `:q` closes just the current view; `:qa` quits the project in all tabs and sessions.

For a separate project tab, use **Open Project in rex.nvim** in the command palette. It goes to the project if it is already open. With options, several files, a pipe, or outside Rex, `nvim` runs plain Neovim.

When the last view of a project closes with unsaved changes, Rex asks whether to save them, discard them or reopen the project. If you do not answer, the text is back the next time you open the project.

`Space` shows a menu of what can follow it. The most useful ones:

| Key | Action |
| --- | --- |
| `Space Space`, `Cmd-P` | Find a file |
| `Space /`, `Cmd-Shift-F` | Search in the project |
| `Space :` | Commands |
| `Cmd-S`, `Cmd-Z`, `Cmd-/` | Save, undo, comment |
| `gd`, `gr`, `K` | Definition, references, documentation |
| `Space c a`, `Space c r` | Code action, rename symbol |
| `Space g g`, `Space g v` | Lazygit in a floating terminal, review the changes |
| `Space r r`, `Space r t` | Run the tests, open a terminal |
| `Ctrl-H/J/K/L` | Move between panes, including the tree and terminals |
| `Space e` | Go to the tree |
| `Space c s`, `Space s s` | Go to the outline of the file, or search in it |
| `Space w v`, `Space w s`, `Space w z` | Split right, split below, zoom |

File and project shortcuts, including `Space Space`, `Cmd-P`, `Space /` and `Cmd-Shift-F`, also work from the tree and outline. They use the last active editor split in the same tab, not the sidebar.

In Neo-tree, `Space` is the leader. Use `Enter` to expand a folder.

| Key | Action |
| --- | --- |
| Click | Select a file or folder |
| `Enter`, double-click | Open a file or expand a folder |
| `s`, `S`, `t` | Open right, below, or in a tab |
| `a`, `A`, `r`, `d` | Add a file, add a folder, rename, delete |
| `y`, `x`, `p` | Copy, cut, paste |
| `H`, `R`, `?`, `q` | Toggle hidden files, refresh, show all keys, close the tree |

The outline lists the functions, types and headings of the file and follows the cursor. In it, `Enter` or a double click goes to a symbol, `h` and `l` fold, `?` shows all keys, and `q` closes it. It is [aerial.nvim](https://github.com/stevearc/aerial.nvim).

## Review what an agent wrote

A coding agent in a Rex terminal can ask you to review its changes. A tab opens with the changed files, and each file with its removed and added lines. Your comments go back to the agent as its next message.

![A list of changed files, a Go file with removed and added lines, and a comment below one of them](assets/review.png)

```sh
rex do -b "$REX_BLOCK" review            # what is not committed
rex do -b "$REX_BLOCK" review base=main title="Fix login redirect"  # the whole branch, and a name for the tab
```

This skill tells Claude Code when and how to do that:

```sh
mkdir -p ~/.claude/skills
ln -s ~/.config/rex/rex_nvim/skills/rex-review ~/.claude/skills/
```

`Space g v` opens the same review without an agent. The comments then go to the clipboard.

| Key | Action |
| --- | --- |
| `i`, `F` | Comment on the line or the selected lines, or on the whole file |
| `Tab`, `Shift-Tab` | Next and previous file |
| `t` | Show the old and the new version side by side, and back |
| `r` | Mark the file as reviewed |
| `e`, `d`, `c` | Edit or delete a comment, list them all |
| `gf` | Open the file in the project |
| `q` | Finish, and send the comments |
| `?` | All keys |

If you close the tab instead, nothing is sent, and your comments are there the next time. The review is [review.nvim](https://github.com/georgeguimaraes/review.nvim) with [codediff.nvim](https://github.com/esmuellert/codediff.nvim), which also downloads a compiled library from its GitHub releases. The first review downloads both.

## Configure

Your settings go in `~/.config/rex.nvim/init.lua`, which runs after the bundled configuration. Add plugins with `vim.pack.add`:

```lua
vim.pack.add({ "https://github.com/folke/tokyonight.nvim" })
vim.cmd.colorscheme("tokyonight")
vim.g.rex_test = "make check" -- the command for Space r r
vim.g.autoformat = false      -- do not format on save
vim.g.rex_review = { codediff = { readonly = false } } -- options for review.nvim
if require("rex_nvim").reviewing then                  -- options for codediff.nvim
  require("codediff").setup({ diff = { layout = "side-by-side" } })
end
```

Without a color scheme of your own, the editor uses the theme that you chose in Rex's settings.

Language servers start when their program is installed. `:Mason` installs more.

While an editor has focus, `Cmd-P` and `Cmd-/` go to it and not to Rex. The tree and outline also take `Cmd-P`, but leave `Cmd-/` to Rex. To change that, or if Neovim is not found, pass options in Rex's `init.lua`:

```lua
require("rex_nvim") { keys = false, nvim = "/path/to/nvim" }
```

## Limits

- Files cannot be dragged into or out of the tree and the editor. In the tree, use `x` or `y`, then `p` to move or copy files. Use the Rex file browser for uploads.
- A clean project (`clean=true`) or a failed plugin download leaves you with the editor only, without the tree and the outline.
- Developed on macOS. Linux and remote hosts are not tested yet.
- Rex's plugin API is experimental and may change between releases.

To work on rex.nvim itself, see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
