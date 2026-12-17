#!/usr/bin/env bash
set -euo pipefail

if [[ $(uname -s) == Darwin ]]; then
  command -v python3 >/dev/null || { echo 'install.sh: macOS requires python3' >&2; exit 2; }
  script_path=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "${BASH_SOURCE[0]}")
else
  script_path=$(readlink -f -- "${BASH_SOURCE[0]}")
fi
root=${script_path%/*}
bin_dir=${HOME}/.local/bin
lib_dir=${HOME}/.local/lib/rex-squad
skill_dir=${HOME}/.agents/skills
with_skill=1

require_dir_arg() {
  local opt=$1 count=$2 val=${3:-}
  if [[ $count -lt 2 || -z $val || $val == -* ]]; then
    echo "$opt requires a directory" >&2
    exit 2
  fi
}

while [[ $# -gt 0 ]]; do
  case $1 in
    --bin-dir|--lib-dir|--skill-dir)
      require_dir_arg "$1" "$#" "${2:-}"
      if [[ $1 == --bin-dir ]]; then bin_dir=$2
      elif [[ $1 == --lib-dir ]]; then lib_dir=$2
      else skill_dir=$2; fi
      shift 2 ;;
    --no-skill) with_skill=0; shift ;;
    -h|--help)
      echo 'Usage: ./install.sh [--bin-dir DIR] [--lib-dir DIR] [--skill-dir DIR] [--no-skill]'
      echo 'Defaults: ~/.local/bin, ~/.local/lib/rex-squad, and ~/.agents/skills.'
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

mkdir -p "$bin_dir" "$lib_dir"
abs_lib_dir=$(cd -- "$lib_dir" && pwd -P)

for mod in ls.lua watch.lua; do
  install -m 0644 "$root/lib/$mod" "$abs_lib_dir/$mod"
done
rm -f "$abs_lib_dir/spawn.lua" "$abs_lib_dir/surface.lua"

# Bake the resolved lib directory into the installed launcher so independent
# --bin-dir and --lib-dir paths (and symlinks to the binary) always find modules.
tmp_bin=$(mktemp "${bin_dir}/.rex-squad.tmp.XXXXXX")
trap 'rm -f "$tmp_bin"' EXIT
escaped_lib=$(printf '%s' "$abs_lib_dir" | sed "s/'/'\\\\''/g" | sed 's/[\\&|]/\\&/g')
sed "s|^REX_SQUAD_INSTALLED_LIB=''\$|REX_SQUAD_INSTALLED_LIB='${escaped_lib}'|" \
  "$root/bin/rex-squad" > "$tmp_bin"
chmod 0755 "$tmp_bin"
mv -- "$tmp_bin" "$bin_dir/rex-squad"
trap - EXIT

printf 'Installed script: %s/rex-squad\n' "$bin_dir"
printf 'Installed modules: %s\n' "$abs_lib_dir"

if [[ $with_skill == 1 ]]; then
  mkdir -p "$skill_dir/rex-squad/agents"
  install -m 0644 "$root/skills/rex-squad/SKILL.md" "$skill_dir/rex-squad/SKILL.md"
  install -m 0644 "$root/skills/rex-squad/agents/openai.yaml" "$skill_dir/rex-squad/agents/openai.yaml"
  printf 'Installed skill: %s/rex-squad\n' "$skill_dir"
fi
printf 'Add %s to PATH if needed. No shell profile was changed.\n' "$bin_dir"
