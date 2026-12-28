# rex.nvim

Open a project in Rex with a file tree and your usual Neovim setup. Show a file in two Rex panes, edit it in one, and undo the change in the other. Each window has its own cursor and scroll position. Buffers, registers, undo history, and language servers belong to one editor.

![The rex.nvim file tree, the LazyVim dashboard, and open.lua with Tokyo Night highlighting in three Rex panes](assets/rex.nvim.png)

*Three live Rex panes captured with `rex capture --format=html` and rendered side by side.*

## Try it without installing

Run the demo from the repository root with `rex` and `nvim` on your PATH.

```sh
nvim --clean -l demo.lua
```

The demo starts a private Rex server, opens temporary files, and checks cursor independence, shared edits, undo, mouse selection, scrolling, and file and text drops. It prints the results in your terminal and stops its server. To test a different Rex build, append the path to its executable.

## Install

Tested on macOS with **Rex for Mac 1.0.2**, **Rex Server 1.1.0-preview.4**, and **Neovim 0.12.6**. LazyVim is optional. The server needs the experimental block plugin API. Check the running server with `rex api call server.version`. [Rex release notes](https://www.superlogical.com/rex/changelog?platform=server)

1. Link the module next to your Rex configuration. Keep the checkout in place while the link is in use.

   ```sh
   git clone https://github.com/floatdrop/rex.nvim.git
   cd rex.nvim
   config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/rex"
   mkdir -p "$config_dir"
   ln -s "$PWD/rex_nvim" "$config_dir/rex_nvim"
   command -v nvim
   ```

2. Add the following to Rex's `init.lua` in that directory. Use the absolute Neovim path printed above. If you have the earlier `module = "rex_nvim"` declaration, replace it with this one to enable native file drops.

   ```lua
   rex.plugin {
     name = "rex.nvim",
     command = {
       "/opt/homebrew/bin/nvim", "--clean", "-i", "NONE", "-l",
       rex.fs.script_dir() .. "/rex_nvim/host.lua",
     },
   }
   ```

   The host looks up the Rex executable using `REX_BIN_DIR`, PATH, then the active server installation on macOS. If you run a custom build, add its absolute path as the next argument after `host.lua`.

3. Load the plugin and check that `rex block types` lists the `dev.floatdrop.rex.nvim` creator.

   ```sh
   rex config check
   rex config reload
   rex block types
   ```

## Open a project

Use `rex ls` and `rex block ls -s SESSION` to find the session and anchor pane IDs. Run this from the checkout, substituting both IDs and your project directory.

```sh
rex do -s SESSION -b BLOCK ./open.lua root="/absolute/path/to/project"
```

A new Rex tab opens with a tree on the left and the main Neovim UI on the right. Click a file to open it. To reproduce the layout in the screenshot, select a file with `j` or `k` and press `v` while the dashboard is open. To start without your configuration, add `clean=true` to the command.

### LazyVim

The normal launch starts `nvim --embed` and loads your Neovim configuration. The `--clean` in the Rex configuration applies to the Lua host. The editor sees `vim.g.rex_nvim` before your init file runs. With a standard LazyVim setup, try `:Lazy` and `<Space>ff` in the main pane.

The first file takes the place of the dashboard. Each additional file opened from the tree gets its own Rex pane. The embedded UI hides Neovim's tabline, including LazyVim's bufferline, so each file appears once. Click an open file to focus its pane or use `v` for a second view.

### Files and panes

| In the tree | Action |
| --- | --- |
| Click or `Enter` | Toggle a directory, focus an open file, or open a file |
| `j` / `k`, arrows, wheel | Move through the tree |
| `h` / `l` | Collapse or expand a directory |
| `v` | Open another view on the right |
| `t` | Open a view in a new Rex tab |
| `r` | Reload the directory |

**Drop files on the tree to copy them.** Drop on a folder to copy into it, on a file to use its parent folder, or on empty space to use the tree root. Originals stay in place. The tree reveals the copy and skips existing names. Dropping a directory on the tree opens it for browsing.

**Drop a file on an editor pane to open it.** Editor panes also accept plain text at the drop position. Click to position the cursor, drag to select, and scroll with the wheel. File drops require a path on the same host as the editor.

| In Neovim | Action |
| --- | --- |
| `:RexTree` | Focus the tree, reopening it if needed |
| `:RexVsplit [file]` | Open a Rex pane on the right |
| `:RexSplit [file]` | Open a Rex pane below |
| `:RexTab [file]` | Open a Rex tab |

Omit the file to show the current buffer again. Ordinary `:split` and `:vsplit` use Neovim's layout inside the main pane. Neovim still has one active window and one editing mode at a time.

**Save your work before restarting the plugin or closing the project.** Closing a secondary pane hides its window. Closing the last normal Neovim window with `:q`, running `:qa`, or closing every Rex block for the project ends the editor. After editing the plugin source, restart the executable plugin with `rex api call server.plugin_restart '{"name":"rex.nvim"}'`.

## How it works

- [open.lua](open.lua) creates a detached editor block and a tab with a tree and a main view. [layout.lua](rex_nvim/layout.lua) creates additional Rex splits and tabs.
- [host.lua](rex_nvim/host.lua) runs Rex's Lua plugin helper and advertises the supported drag sources and drop targets in its initial descriptor. This uses the preview build's internal helper interface, which may change between releases.
- [init.lua](rex_nvim/init.lua) manages the project process and renders styled cells with `rex.tui`. [tree.lua](rex_nvim/tree.lua) reads directories and handles keyboard, mouse, and drag events.
- [ui.lua](rex_nvim/ui.lua) speaks MessagePack-RPC to the embedded editor. [screen.lua](rex_nvim/screen.lua) composes Neovim's grids, including floating windows, and maps mouse positions back to grid coordinates. [client.lua](rex_nvim/client.lua) runs in the editor and links Rex views to Neovim windows. [Neovim UI protocol](https://neovim.io/doc/user/api-ui-events/#ui-multigrid)

To inspect a live view, use its block ID in the following command. Two views of the same file should share `pid` and `buffer` and have different `window` and `grid` values.

```sh
rex block call -s SESSION -b VIEW_BLOCK state
```
