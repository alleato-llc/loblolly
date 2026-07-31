#!/bin/bash
# Fails when business logic appears in the view layer.
#
# See CLAUDE.md. Views render; they do not decide. This catches the mechanical
# cases -- domain vocabulary and domain thresholds leaking into SwiftUI -- and
# is deliberately impossible to suppress inline, so a hit means restructure.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1   # swift/
VIEWS="App/Sources/Views"
status=0

report() {
  # $1 = description, $2 = grep output
  if [ -n "$2" ]; then
    printf '\n\033[31m✘ %s\033[0m\n' "$1"
    printf '%s\n' "$2" | sed 's|^|    |'
    status=1
  fi
}

# 1. EXPLAIN JSON keys. Views go through Model accessors instead.
report "EXPLAIN JSON keys referenced in a view" \
  "$(grep -rn '\.raw\[' "$VIEWS" 2>/dev/null)"

# 2. Domain thresholds. Views take a Severity, not a number to compare.
#    Excludes anything on a line that is plainly layout (font/frame/padding...).
report "Domain threshold compared in a view" \
  "$(grep -rnE '(estimationFactor|actualLoops|planRows|actualRows|share|factor)[^a-zA-Z]*(>=|<=|>|<)[[:space:]]*[0-9]' "$VIEWS" 2>/dev/null \
    | grep -vE 'font|frame|padding|size:|width|height|spacing|opacity|radius|lineLimit|zoom|scale')"

# 3. Sorting or filtering domain collections. Ordering is an Analysis concern.
report "Domain data sorted or filtered in a view" \
  "$(grep -rnE '(allNodes|glossary|findings|conditions|metrics)\b[^\n]*\.(filter|sorted)\(' "$VIEWS" 2>/dev/null)"

# 4. Parsing server or plan text.
report "Server output parsed in a view" \
  "$(grep -rnE '\.(split|components)\(separatedBy|\.split\(separator' "$VIEWS" 2>/dev/null)"

if [ "$status" -eq 0 ]; then
  printf '\033[32m✔ layering clean\033[0m — no business logic found in %s\n' "$VIEWS"
else
  printf '\n\033[31mLayering check failed.\033[0m Move the logic into '
  printf 'Model/, Analysis/, Layout/ or Query/ — see CLAUDE.md.\n'
fi
exit "$status"
