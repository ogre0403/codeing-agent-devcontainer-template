const fs = require('fs');

const path = process.argv[2] || '/opt/nvim/lua/kickstart/plugins/treesitter.lua';
let source = fs.readFileSync(path, 'utf8');

function replaceOnce(oldText, newText) {
	if (source.split(oldText).length !== 2) {
		throw new Error(`Unexpected kickstart treesitter.lua format: ${oldText}`);
	}
	source = source.replace(oldText, () => newText);
}

replaceOnce(
	"require('nvim-treesitter').install(parsers)\n",
	[
		'local function has_c_compiler()',
		'  local cc = vim.env.CC',
		"  if cc and cc ~= '' and vim.fn.executable(cc) == 1 then return true end",
		"  return vim.fn.executable 'cc' == 1 or vim.fn.executable 'gcc' == 1 or vim.fn.executable 'clang' == 1",
		'end',
		'',
		'if has_c_compiler() then',
		"  require('nvim-treesitter').install(parsers)",
		'end',
		'',
	].join('\n'),
);

replaceOnce(
	'    elseif vim.tbl_contains(available_parsers, language) then\n',
	'    elseif vim.tbl_contains(available_parsers, language) and has_c_compiler() then\n',
);

fs.writeFileSync(path, source);
