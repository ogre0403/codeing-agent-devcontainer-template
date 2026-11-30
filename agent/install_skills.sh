#!/bin/sh

set -eu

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

# Install Herdr skill from the bundled skill file
mkdir -p ~/.agents/skills/herdr
herdr --skill > ~/.agents/skills/herdr/SKILL.md

# Install ELI5 (Explain Like I Am 5)
#
tmp=$(mktemp -d)
git clone https://github.com/DreambigOu/ELI5.git "$tmp/skills"
cp -a -- "$tmp"/skills/skills/eli5 ~/.agents/skills/
rm -rf "$tmp"
