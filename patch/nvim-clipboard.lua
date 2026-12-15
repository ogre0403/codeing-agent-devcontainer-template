-- Herdr Core terminals do not currently answer OSC 52 clipboard read requests.
-- Use OSC 52 for copying when running inside a herdr-core terminal
-- (HC_TERMINAL_ID is set), but keep normal Neovim paste operations local and
-- responsive. Other environments, including the standalone tmux launcher, keep
-- their existing clipboard provider.
if not vim.env.HC_TERMINAL_ID or vim.env.HC_TERMINAL_ID == '' then
  return
end

local osc52 = require('vim.ui.clipboard.osc52')

local local_clipboards = {}

local function copy(reg)
  local send = osc52.copy(reg)
  return function(lines, regtype)
    local_clipboards[reg] = { vim.deepcopy(lines), regtype }
    send(lines, regtype)
  end
end

local function paste(reg)
  return function()
    return vim.deepcopy(local_clipboards[reg] or { {}, 'v' })
  end
end

vim.g.clipboard = {
  name = 'OSC 52 (Herdr, copy only)',
  copy = {
    ['+'] = copy('+'),
    ['*'] = copy('*'),
  },
  paste = {
    ['+'] = paste('+'),
    ['*'] = paste('*'),
  },
  cache_enabled = 0,
}
