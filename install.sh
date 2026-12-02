#!/usr/bin/env bash
# Install or update the factory in a repo, and add a project to it.
# Usage: ./install.sh /path/to/repo [project-name]
# Run once per project. A repo can hold several projects; each gets its own
# folder factory/<project-name>/ with its own config.json, CODEBASE.md and
# REPORT.md. A repo's original project may keep its files directly in factory/.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
target="${1:?usage: ./install.sh /path/to/repo [project-name]}"
name="${2:-$(basename "$target")}"
case "$name" in
  *[!a-z0-9-]*|"") echo "Project name must be lowercase letters, digits and hyphens: '$name'" >&2; exit 1 ;;
esac
mkdir -p "$target/.claude/agents" "$target/.claude/commands" "$target/factory"
cp "$here"/agents/*.md "$target/.claude/agents/"
cp "$here"/commands/*.md "$target/.claude/commands/"
cp "$here/templates/TRACING.md" "$target/factory/TRACING.md"
cp "$here/templates/PROJECTS.md" "$target/factory/PROJECTS.md"
echo "Factory agents, commands and shared rules installed in $target"

legacy="$target/factory/config.json"
if [ -f "$legacy" ] && grep -q "\"project\": \"$name\"" "$legacy"; then
  echo "Project '$name' already uses factory/ as its folder. Left as it is."
elif [ -f "$target/factory/$name/config.json" ]; then
  echo "Project '$name' already has factory/$name/. Left as it is."
else
  mkdir -p "$target/factory/$name"
  sed "s/\"project\": \"[^\"]*\"/\"project\": \"$name\"/" "$here/templates/config.json" > "$target/factory/$name/config.json"
  echo "Created factory/$name/config.json. Set supabase_project_id, paths and checks."
fi
echo "Projects in this repo:"
for f in "$target"/factory/config.json "$target"/factory/*/config.json; do
  [ -f "$f" ] || continue
  printf '  %s  (%s)\n' "$(sed -n 's/.*"project": "\([^"]*\)".*/\1/p' "$f" | head -1)" "${f#"$target"/}"
done
