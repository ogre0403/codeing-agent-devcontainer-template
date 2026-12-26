#!/bin/sh

set -eu

# .NET apps (officecli) require ICU. The image should ship libicu76, but
# fall back to invariant mode so already-built images without the fix still work.
if ! ldconfig -p 2>/dev/null | grep -q libicu; then
    if [ ! -e /usr/lib/x86_64-linux-gnu/libicuuc.so.76 ] && [ ! -e /usr/lib/aarch64-linux-gnu/libicuuc.so.76 ] && [ ! -e /usr/lib/libicuuc.so* ]; then
        export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
    fi
fi
# `locales` may not be installed on older images; ensure en_US.UTF-8 exists or fall back.
if ! locale -a 2>/dev/null | grep -qi "en_US.utf8\|en_US.UTF-8"; then
    export LANG=C.UTF-8 LC_ALL=C.UTF-8 2>/dev/null || true
fi

# Install openspec skill global
tmp=$(mktemp -d)
openspec init --scope global --tools opencode "$tmp"
rm -rf "$tmp"

# Install Zillaforge Skill
tmp=$(mktemp -d) 
git clone https://github.com/Zillaforge/skills.git "$tmp/skills"
cp -a -- "$tmp"/skills/zillaforge-* ~/.agents/skills/
rm -rf "$tmp"

# Install officecli skill
officecli install

# Install herdr-core skill atomically via same-filesystem temp file when hc is available
if command -v hc >/dev/null 2>&1; then
    hc_skill_dir="${HOME}/.agents/skills/herdr-core"
    mkdir -p "$hc_skill_dir"
    tmp_hc_skill="$(mktemp "${hc_skill_dir}/.SKILL.md.XXXXXX")"
    tmp_hc_raw="$(mktemp "${hc_skill_dir}/.SKILL.md.raw.XXXXXX")"
    if hc --skill > "$tmp_hc_raw" && [ -s "$tmp_hc_raw" ]; then
        # hc --skill historically emits raw markdown without YAML frontmatter,
        # which is not a valid SKILL.md. Inject a compliant frontmatter block
        # when missing so the result is always a valid skill file. If a future
        # hc version already emits frontmatter, keep its output verbatim.
        if head -n 1 "$tmp_hc_raw" | grep -q "^---"; then
            mv -f "$tmp_hc_raw" "$tmp_hc_skill"
        else
            {
                printf '%s\n' '---'
                printf '%s\n' 'name: herdr-core'
                printf '%s\n' 'description: Manage persistent terminals and delegate work with hc (herdr-core) - run programs in terminals that stay alive, delegate tasks to sub-agents, and manage remote machines. Use when you need to create terminals, delegate work via hc run/send/wait/read, or handle long-running processes.'
                printf '%s\n' '---'
                printf '\n'
                cat "$tmp_hc_raw"
            } > "$tmp_hc_skill"
            rm -f "$tmp_hc_raw"
        fi
        mv -f "$tmp_hc_skill" "${hc_skill_dir}/SKILL.md"
        rm -rf "${HOME}/.agents/skills/herdr"
    else
        rm -f "$tmp_hc_skill" "$tmp_hc_raw"
        echo "install_skills: warning: hc --skill failed or returned empty output; skipping herdr-core skill" >&2
    fi
else
    echo "install_skills: hc not found; skipping herdr-core skill" >&2
fi

# Install ELI5 (Explain Like I Am 5)
#
tmp=$(mktemp -d)
git clone https://github.com/DreambigOu/ELI5.git "$tmp/skills"
cp -a -- "$tmp"/skills/skills/eli5 ~/.agents/skills/
rm -rf "$tmp"

# Install agent-browser skill via official registry (https://skills.sh)
# 官方指令：npx skills add vercel-labs/agent-browser，統一安裝到 ~/.agents/skills
mkdir -p ~/.agents/skills
if command -v npx >/dev/null 2>&1; then
    npx -y skills add vercel-labs/agent-browser -g -y || echo "install_skills: warning: failed to install agent-browser skill" >&2
else
    echo "install_skills: npx not found; skipping agent-browser skill" >&2
fi

# Install hc-tui skill via official registry (https://skills.sh)
# 官方指令：npx skills add followcat/hc-tui，統一安裝到 ~/.agents/skills
mkdir -p ~/.agents/skills
if command -v npx >/dev/null 2>&1; then
    npx -y skills add followcat/hc-tui -g -y || echo "install_skills: warning: failed to install hc-tui skill" >&2
else
    echo "install_skills: npx not found; skipping hc-tui skill" >&2
fi
