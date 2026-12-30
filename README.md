# rex.nvim

An IDE inside the [Rex](https://www.superlogical.com/rex/) terminal. Neovim edits the text, and the file tree, the splits, the tabs and the terminals around it are Rex panes.

![A Rex window with four panes: a project tree, the outline of a Go file, the file with a completion menu open, and test results in a terminal](assets/editor.png)

On its own, Neovim draws its splits, tabs and file tree inside one terminal pane, while Rex has splits and tabs of its own around it. rex.nvim hands Neovim's windows to Rex instead. `:vsplit` opens a Rex pane and `:tabedit` opens a Rex tab, even when it's a plugin that calls them.

There are two ways to use it:

- **[The bundled config](#the-bundled-config)** is a complete setup made for Rex, and what the pictures show.
- **[Your own config](#your-own-config)** is the one you already have in `~/.config/nvim`, with your keys and plugins.

[This post](https://strukchinsky.ru/blog/rex-nvim/) explains how it works, with more screenshots.

## Install

You'll need Neovim 0.12 or 0.13, `git`, `rg` and Rex Server 1.1.0-preview.4 or later.

```sh
git clone https://github.com/floatdrop/rex.nvim ~/.config/rex/rex_nvim
echo 'require("rex_nvim")()' >> ~/.config/rex/init.lua
echo '. ~/.config/rex/rex_nvim/nvim.sh' >> ~/.zshrc   # or ~/.bashrc
rex config reload
```

For your own config, the line in `~/.config/rex/init.lua` is `require("rex_nvim") { config = "nvim" }`.

Open a new Rex terminal and type `nvim`. The first start of the bundled config takes 10 to 20 seconds, because it downloads the plugins.

On macOS it is tested with the real app. On Linux only the automatic tests run, and remote hosts are not tested. Rex's plugin API is still experimental, so a new version of Rex may break things.

To update, pull and reload, then quit your open projects with `:qa` and open them again:

```sh
git -C ~/.config/rex/rex_nvim pull && rex config reload
```

## Using it

This is the same with either config.

`nvim`, `nvim FILE` or `nvim FOLDER` replaces the shell pane with the editor. Close the last editor and the shell is back. Anything else, such as `nvim -d a b`, runs plain Neovim.

There's one Neovim per project. Open the project in a second pane and you get another view of the same files. `:q` closes a view, `:qa` closes the project everywhere.

You won't be asked about unsaved changes. The text and its undo history are there when you open the project again, also after Rex restarts. `:q!` throws the changes away.

`Ctrl-W` with `H/J/K/L` moves between files, the tree and terminals. `:RexTerminal` opens a terminal below the file, and `Cmd-S` saves.

## The bundled config

Search, completion, language servers, formatting and git work from the first start, in whatever theme you've set in Rex. The file tree opens with the project. `:Mason` installs language servers.

| Finding a file | Lazygit |
| --- | --- |
| ![The file finder in a floating pane, with a preview beside the list](assets/finder.png) | ![Lazygit in a floating pane over the editor](assets/lazygit.png) |

`Space` opens a menu with everything in it. The most useful keys:

| Keys | |
| --- | --- |
| `Space Space` or `Cmd-P` | find a file |
| `Space /` or `Cmd-Shift-F` | search in the project |
| `gd`, `gr`, `K` | definition, references, documentation |
| `Space c a`, `Space c r` | code action, rename |
| `Space e`, `Space c s` | file tree, outline |
| `Space g g` | lazygit |
| `Space r r`, `Space r t` | run the tests, open a terminal |
| `Ctrl-H/J/K/L` | move between panes |

The tree is [Neo-tree](https://github.com/nvim-neo-tree/neo-tree.nvim) and the outline is [aerial.nvim](https://github.com/stevearc/aerial.nvim). Press `?` in either for its keys. You can't drag files in the tree: `x` or `y` and then `p` moves or copies them.

Add your own settings and plugins in `~/.config/rex.nvim/init.lua`:

```lua
vim.pack.add({ "https://github.com/folke/tokyonight.nvim" })
vim.cmd.colorscheme("tokyonight") -- instead of the Rex theme
vim.g.rex_test = "make check"     -- what Space r r runs
vim.g.autoformat = false          -- don't format on save
```

`:lua vim.pack.update()` updates the plugins.

## Your own config

```lua
require("rex_nvim") { config = "nvim" }
```

The name is a folder in `~/.config`, so `config = "kickstart"` works too. If you switch from the bundled config, quit open projects with `:qa` and run `rex config reload`.

Your keys for moving between windows, such as `Ctrl-H`, move between Rex panes. rex.nvim knows some plugins and does more for them:

| Plugin | In Rex |
| --- | --- |
| [snacks.nvim](https://github.com/folke/snacks.nvim) pickers, [Telescope](https://github.com/nvim-telescope/telescope.nvim) | open in a floating pane |
| [Neo-tree](https://github.com/nvim-neo-tree/neo-tree.nvim) | `:Neotree` is the project tree |
| [aerial.nvim](https://github.com/stevearc/aerial.nvim) | `:AerialToggle` is the outline |

Other plugins look like they do in plain Neovim, with their splits as Rex panes. Large popups, such as those of [fzf-lua](https://github.com/ibhagwan/fzf-lua), [lazy.nvim](https://github.com/folke/lazy.nvim) and [Mason](https://github.com/mason-org/mason.nvim), get a floating pane too. Small ones show inside the pane.

The tree doesn't open by itself, and Rex keeps `Cmd-P` and `Cmd-/`. `:colorscheme rex` gives you the theme of the bundled config. `vim.g.rex_nvim` is set, in case your config should do something different in Rex.

Tested with [LazyVim](https://www.lazyvim.org) and [kickstart.nvim](https://github.com/nvim-lua/kickstart.nvim).

## Reviewing what an agent wrote

A coding agent in a Rex terminal can ask you to look at its changes. You get a tab with the changed files and a diff of each.

![A list of changed files beside the diff of launch.go, with an issue left under a changed line](assets/review.png)

Press `i` on a line to comment on it, `Tab` for the next file, and `q` when you're done. The comments go back to the agent as its next message. `?` shows the other keys.

This teaches Claude Code to ask for a review:

```sh
mkdir -p ~/.claude/skills
ln -s ~/.config/rex/rex_nvim/skills/rex-review ~/.claude/skills/
```

Other agents can run `rex do -b "$REX_BLOCK" review`, with `base=main` to include commits. `:RexReview` opens a review without an agent and copies your comments to the clipboard.

The review itself is [review.nvim](https://github.com/georgeguimaraes/review.nvim) on top of [codediff.nvim](https://github.com/esmuellert/codediff.nvim), which downloads a compiled library from its GitHub releases the first time. It always runs in the bundled config.

## Options

All of them go in the line in `~/.config/rex/init.lua`:

```lua
require("rex_nvim") {
  config = "nvim",        -- your own config, from ~/.config/nvim
  keys = false,           -- leave Cmd-P and Cmd-/ to Rex in the bundled config too
  nvim = "/path/to/nvim", -- if Neovim isn't found
}
```

---

[Contributing](CONTRIBUTING.md) · [MIT license](LICENSE)
