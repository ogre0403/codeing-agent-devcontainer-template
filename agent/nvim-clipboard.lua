-- Herdr does not currently answer OSC 52 clipboard read requests. Use OSC 52
-- for copying, but keep normal Neovim paste operations local and responsive.
-- Other environments, including the standalone tmux launcher, keep their
-- existing clipboard provider.
if vim.env.HERDR_ENV ~= '1' then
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
