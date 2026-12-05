#!/usr/bin/env bash
# Print the CHANGELOG.md section of one version as a small HTML fragment, for
# the Sparkle update dialog (release.sh embeds it in the appcast <description>,
# so the dialog shows a summary instead of loading a web page).
#
#   scripts/release-notes.sh 0.4.1
#
# Exits 1 when CHANGELOG.md has no "## [<version>]" section.
set -euo pipefail

VERSION="${1:?usage: scripts/release-notes.sh <version>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

SECTION="$(awk -v head="## [$VERSION]" '
  index($0, head) == 1 { found = 1; next }
  found && /^## \[/    { exit }
  found                { print }
' "$ROOT/CHANGELOG.md")"
[[ -n "${SECTION//[[:space:]]/}" ]] || { echo "✗ no CHANGELOG.md section for $VERSION" >&2; exit 1; }

# Escape HTML first (this also keeps "]]>" out of the CDATA block), then map
# the Markdown subset the changelog uses: ### headings, "- " items, `code`, **bold**.
BODY="$(printf '%s\n' "$SECTION" \
  | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' \
        -e 's/`\([^`]*\)`/<code>\1<\/code>/g' \
        -e 's/\*\*\([^*]*\)\*\*/<strong>\1<\/strong>/g' \
  | awk '
      /^### /          { if (inlist) { print "</ul>"; inlist = 0 } sub(/^### /, ""); print "<h3>" $0 "</h3>"; next }
      /^- /            { if (!inlist) { print "<ul>"; inlist = 1 } sub(/^- /, ""); print "<li>" $0 "</li>"; next }
      /^[[:space:]]*$/ { next }
                       { if (inlist) { print "</ul>"; inlist = 0 } print "<p>" $0 "</p>" }
      END              { if (inlist) print "</ul>" }
  ')"

cat <<HTML
<style>
:root { color-scheme: light dark; }
body { font: 13px -apple-system, sans-serif; line-height: 1.45; margin: 10px 14px; }
h3 { font-size: 13px; margin: 12px 0 4px; }
ul { margin: 0; padding-left: 18px; }
li { margin: 3px 0; }
code { font: 12px ui-monospace, monospace; }
</style>
$BODY
HTML
