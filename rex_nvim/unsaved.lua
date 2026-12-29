-- Prints which files of a project are not saved, for nvim.sh. Run with nvim -l.
local daemon = dofile(vim.fn.fnamemodify(arg[0], ":p:h") .. "/daemon.lua")
local ok, chan = pcall(vim.fn.sockconnect, "pipe", daemon.socket(arg[1], "bundled"), { rpc = true })
if ok then io.write(vim.rpcrequest(chan, "nvim_exec_lua", "return require('rex_nvim').unsaved()", {})) end
