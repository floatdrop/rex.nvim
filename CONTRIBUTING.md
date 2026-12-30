# Working on rex.nvim

To use your copy, link it where the README clones it:

```sh
ln -s "$PWD" ~/.config/rex/rex_nvim
```

## Test

```sh
nvim --clean -l tests/run.lua          # all suites at once
nvim --clean -l tests/run.lua tree     # one suite
```

Each suite starts a private Rex server with its own configuration and state, and leaves yours alone. Only the real app can switch tabs, so the suites use a stand-in. The `config`, `own`, `tree`, `outline`, `shell` and review suites download plugins. Set `REX=/path/to/rex` to test another build, or `KEEP=1` to keep a failed suite's files. After changing the source, run `rex config reload`. Changes to `client.lua`, `plugins.lua`, `closing.lua`, `review.lua` or `config/` need a new Neovim, so also quit the project with `:qa` and reopen it. For launcher changes, source `nvim.sh` again.

GitHub runs all suites on macOS and Linux, with Neovim 0.12 and 0.13 and the newest preview of Rex, for every pull request and every push to `main`. `.github/setup.sh` installs what they need.

Each project's socket, log and unsaved text are in `~/.local/state/rex.nvim`.

## Configurations

`client.lua` and `plugins.lua` run before any configuration, the one in `config/` or a person's own. `client.lua` knows windows and panes but no plugins. Whatever a plugin needs to work well in Rex goes in `plugins.lua`, which changes its module when it gets loaded. Popups need nothing there: `ui.lua` moves each one that covers at least half of its pane to a floating pane. `config/` is for preferences: options, keys and which plugins to use.

## Commands for plugins and scripts

`:RexVsplit`, `:RexSplit` and `:RexTab` open a file or the current buffer in a pane, `:RexTree` and `:RexOutline` go to the tree and the outline, `:RexReview` reviews what is not committed, and `:RexTerminal [command]` opens a Rex terminal. In Neovim, `require("rex_nvim")` has `open`, `terminal`, `layer`, `review`, `tree`, `outline`, `zoom` and `navigate`.

`rex do review` takes `path=FOLDER`, `base=BRANCH`, `target=BRANCH` and `title=TEXT`, the name of the tab. A review runs in a Neovim of its own.

`rex do open_project` takes `root=FOLDER`, `path=FILE` and `clean=true`, which leaves out any configuration, the tree and the outline. The `view`, `tree` and `outline` are separate Rex blocks backed by external windows of the same Neovim. By default it opens or reuses a project tab. `rex do -b "$REX_BLOCK" open_project same_tab=true` replaces the calling shell pane with tiles instead. The action returns immediately; `nvim.sh` waits for Rex to put the detached `shell` block back in the layout.
