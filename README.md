# rex.nvim

An IDE that runs inside [Rex](https://www.superlogical.com/rex/). Neovim edits the text. Rex does the rest: the file tree, splits, tabs, search popups and terminals are all Rex panes.

![A project tree, a Go file with an error marked, and project search in a floating pane](assets/rex.nvim.png)

*Two tiled panes and a floating one, captured with `rex capture --format=html` and drawn next to each other.*

- **Your work outlives its panes.** Each project has one Neovim that keeps running when you close the tab, restart the plugin or restart the Rex server. Open the project again and unsaved text, undo history and cursor are where you left them. If Neovim itself is killed, unsaved text is recovered from its swap files.
- **Every split is a Rex pane.** `:vsplit`, `:split`, `:help` and `:tabedit` open Rex panes and tabs, also when a plugin calls them. Panes share buffers, undo and language servers, and each has its own cursor.
- **Files move by drag and drop.** Drop files on the tree to copy them in, drag inside the tree to move them, or drop one on an editor to open it.
- **It comes configured.** Search, completion, language servers, formatting, linting and git work without a Neovim setup. Your own `~/.config/nvim` is neither read nor changed.

## Install

You need Neovim 0.12 or later, `git` and `rg`, and a Rex server with the experimental block plugin API. rex.nvim is developed on macOS with Rex Server 1.1.0-preview.4 and Neovim 0.12.6. The plugin API is undocumented and may change between Rex releases.

```sh
git clone https://github.com/floatdrop/rex.nvim.git
cd rex.nvim
mkdir -p ~/.config/rex
ln -s "$PWD/rex_nvim" ~/.config/rex/rex_nvim
```

Add this to `~/.config/rex/init.lua`:

```lua
require("rex_nvim.setup")()
```

Then load it:

```sh
rex config check
rex config reload
```

If Neovim is somewhere unusual, pass its path: `require("rex_nvim.setup") { nvim = "/path/to/nvim" }`.

## Open a project

Run **Open Project in rex.nvim** from Rex's command palette, or from a shell:

```sh
rex do open_project
rex do open_project root=/path/to/project
```

Without `root`, it opens the git repository that the focused pane is in. `path=FILE` opens a file in its project. If this session already has a tab for the project, it goes there.

To type `nvim` instead, add this to `~/.zshrc` or `~/.bashrc`:

```sh
. ~/.config/rex/rex_nvim/nvim.sh
```

In a Rex terminal, `nvim`, `nvim FILE` and `nvim FOLDER` then open the project in rex.nvim. With options or several files, in a pipe, or outside Rex you get plain Neovim, and so do programs that start it themselves, such as `git commit`.

The first start downloads the plugins, which takes a few seconds. Add `clean=true` for a bare Neovim without the bundled configuration.

**Closing the tab does not quit Neovim.** Use `:qa` when you are done with a project.

## Keys

`Space` shows a menu of what can follow it. The most useful ones:

| Key | Action |
| --- | --- |
| `Space Space`, `Cmd-P` | Find a file |
| `Space /`, `Cmd-Shift-F` | Search in the project |
| `Space :` | Commands |
| `Cmd-S`, `Cmd-Z`, `Cmd-/` | Save, undo, comment |
| `gd`, `gr`, `K` | Definition, references, documentation |
| `Space c a`, `Space c r` | Code action, rename symbol |
| `Space g g` | Lazygit in a floating terminal |
| `Space r r`, `Space r t` | Run the tests, open a terminal |
| `Ctrl-H/J/K/L` | Move between panes, including the tree and terminals |
| `Space e` | Go to the tree |
| `Space w v`, `Space w s`, `Space w z` | Split right, split below, zoom |

Rex uses `Cmd-P` and `Cmd-/` too, for Go to Anything and the sidebar. They go to the editor while one is focused, and work as usual everywhere else. To leave them to Rex, use `require("rex_nvim.setup") { keys = false }`. A shortcut that you set in the app's own settings always wins. Other `Cmd` keys that Rex uses, such as `Cmd-Shift-P`, stay with Rex.

In the tree:

| Key | Action |
| --- | --- |
| `Enter`, `l`, click | Open in the active pane, or expand a folder |
| `v`, `s`, `t` | Open right, below, or in a tab |
| `a`, `r`, `d` | Add (end with `/` for a folder), rename or move, delete |
| `y`, `u`, `R`, `?` | Copy path, upload, reload, all keys |

Renames tell the language server, so imports can follow. Deleted files go to the trash. On a host without a `trash` or `gio` command, the tree says so and asks again before it erases anything.

## Configure

Your settings go in `~/.config/rex.nvim/init.lua`, which runs after the bundled configuration. Add plugins with `vim.pack.add`:

```lua
vim.pack.add({ "https://github.com/folke/tokyonight.nvim" })
vim.cmd.colorscheme("tokyonight")
vim.g.rex_test = "make check" -- the command for Space r r
vim.g.autoformat = false      -- do not format on save
```

Language servers start when their program is installed. `:Mason` installs more. `require("rex_nvim")` has the pane functions the bundled keys use: `open`, `terminal`, `layer`, `tree`, `zoom` and `navigate`.

| Command | Opens |
| --- | --- |
| `:RexVsplit [file]`, `:RexSplit [file]`, `:RexTab [file]` | A pane to the right, below, or in a tab |
| `:RexTree` | The tree |
| `:RexTerminal [command]` | A Rex terminal |

## Limits

- **Files from another computer cannot be dropped on these panes.** Rex does not pass their content to plugins like this one. Press `u` in the tree to open Rex's own file browser, and drop them there.
- **Files cannot be dragged out of the tree** into other panes or apps, only within it. Rex needs a file handle for that, which a plugin like this one cannot give. Press `y` to copy the path instead.
- **The cursor in insert mode is a tinted cell,** not a thin line, because plugins cannot use the terminal cursor.
- **Neovim has one active window and one mode.** Two people cannot type in two panes at once.
- **On Linux, a service manager may stop Neovim together with Rex.** Swap files still protect unsaved text. This has not been tested.

## Develop

```sh
nvim --clean -l tests/run.lua          # all suites at once, about 15 seconds
nvim --clean -l tests/run.lua tree     # one suite
```

Each suite starts a private Rex server with its own configuration and state, and leaves yours alone. The `config` suite downloads the bundled plugins. Set `REX=/path/to/rex` to test another build, or `KEEP=1` to keep a failed suite's files. After changing the source, reload it with `rex api call server.plugin_restart '{"name":"rex.nvim"}'`. Changes to `client.lua`, `files.lua` or `config/` need a new Neovim, so also run `:qa`.

| File | Runs in | Does |
| --- | --- | --- |
| `setup.lua` | Rex | Declares the plugin and the `open_project` action |
| `nvim.sh` | your shell | Makes `nvim` run `open_project` in Rex terminals |
| `host.lua` | plugin process | Runs Rex's plugin helper and declares what can be dropped |
| `init.lua`, `tree.lua`, `layout.lua` | plugin process | The panes, the tree, and where new panes go |
| `ui.lua`, `screen.lua` | one process per open project | Connects panes to Neovim and draws its windows |
| `daemon.lua` | same | Finds the project's Neovim or starts it |
| `client.lua`, `files.lua` | Neovim | Turns windows into panes; file operations and git status |
| `config/init.lua` | Neovim | The bundled configuration |

Each project's socket and log are in `~/.local/state/rex.nvim`.
