#!/usr/bin/env bash
# Install or update the factory in a project repo.
# Usage: ./install.sh /path/to/project [project-name]
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
target="${1:?usage: ./install.sh /path/to/project [project-name]}"
name="${2:-$(basename "$target")}"
mkdir -p "$target/.claude/agents" "$target/.claude/commands" "$target/factory"
cp "$here"/agents/*.md "$target/.claude/agents/"
cp "$here"/commands/*.md "$target/.claude/commands/"
cp "$here/templates/TRACING.md" "$target/factory/TRACING.md"
if [ ! -f "$target/factory/config.json" ]; then
  sed "s/\"project\": \"[^\"]*\"/\"project\": \"$name\"/" "$here/templates/config.json" > "$target/factory/config.json"
  echo "Created factory/config.json for project '$name'. Check supabase_project_id."
fi
echo "Factory agents and commands installed in $target/.claude"
