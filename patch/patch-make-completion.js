const fs = require('fs');

const path = '/usr/share/zsh/functions/Completion/Unix/_make';
let source = fs.readFileSync(path, 'utf8');

function replaceOnce(oldText, newText) {
	if (source.split(oldText).length !== 2) {
		throw new Error(`Unexpected zsh _make completion format: ${oldText}`);
	}
	source = source.replace(oldText, () => newText);
}

replaceOnce(
	'        _make-parseMakefile < $f\n',
	'        { _make-parseMakefile < "$f" } 2>/dev/null\n',
);

const start = source.indexOf('    file=${(v)opt_args[(I)(-f|--file|--makefile)]}');
const end = source.indexOf("    if [[ $PREFIX == *'='* ]]", start);
if (start < 0 || end < 0) {
	throw new Error('Unexpected zsh _make target completion format');
}

const target = [
	'    local -a makefiles',
	'    file=${(v)opt_args[(I)(-f|--file|--makefile)]}',
	'    if [[ -n $file ]]',
	'    then',
	'      [[ $file == [^/]* ]] && file=$basedir/$file',
	'      makefiles=( "$file" )',
	'    else',
	'      # Globbing matches actual directory entries, even on case-insensitive mounts.',
	'      if [[ $is_gnu == gnu ]]; then',
	'        makefiles+=( "$basedir"/GNUmakefil[e](N) )',
	'      fi',
	'      makefiles+=( "$basedir"/makefil[e](N) "$basedir"/Makefil[e](N) )',
	'    fi',
	'',
	'    for file in "${makefiles[@]}"',
	'    do',
	'      [[ -r $file ]] || continue',
	'      if [[ $is_gnu == gnu ]]',
	'      then',
	'        if zstyle -t ":completion:${curcontext}:targets" call-command; then',
	'          _make-parseMakefile < <(_call_program targets "$words[1]" -nsp --no-print-directory -f "$file" --always-make 2> /dev/null)',
	'          break',
	'        else',
	'          { _make-parseMakefile < "$file" } 2>/dev/null && break',
	'        fi',
	'      else',
	'        if [[ $OSTYPE == (freebsd|dragonfly|netbsd)* || /$words[1] == */bmake* ]]; then',
	'          TARGETS+=(${=${(f)"$(_call_program targets "$words[1]" -s -f "$file" -V.ALLTARGETS 2> /dev/null)"}})',
	'          _make-parseMakefile < <(_call_program targets "$words[1]" -nsdg1Fstdout -f "$file" .PHONY 2> /dev/null)',
	'          break',
	'        else',
	'          { _make-parseMakefile < "$file" } 2>/dev/null && break',
	'        fi',
	'      fi',
	'    done',
	'',
].join('\n') + '\n';

source = source.slice(0, start) + target + source.slice(end);
fs.writeFileSync(path, source);
