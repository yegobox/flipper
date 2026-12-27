#!/usr/bin/env bash
#
# No raw `SnackBar(`.
#
# Every short message in Flipper is one card: `showFlipperMessage` from
# flipper_design_system. Before it there were six looks for the same thing,
# and each new screen added another.
#
#   showFlipperMessage(
#     context,
#     l10n.saved,
#     tone: FlipperMessageTone.success,
#   );
#
# After an await, keep the messenger instead of the context:
#   ScaffoldMessenger.of(context).showFlipperMessage(...)
#
# Usage: scripts/ci/no_raw_snackbars.sh
set -euo pipefail
cd "$(dirname "$0")/../.."

# Paths are excluded by grep itself, never by filtering the matched text. The
# one file that may build a SnackBar is excluded by its name.
# The leading group skips comments but lets a URL's `://` through, and `SnackBar`
# at the end of a line counts too: its parenthesis may be on the next one.
hits=$(grep -rnE '^([^/]|/[^/]|://)*(^|[^A-Za-z0-9_])SnackBar[[:space:]]*(\(|$)' \
  --include='*.dart' --exclude='*.g.dart' --exclude='flipper_message.dart' \
  --exclude-dir=test --exclude-dir=build --exclude-dir=.dart_tool \
  packages apps 2>/dev/null || true)

if [[ -n "$hits" ]]; then
  echo "Raw SnackBar( found. Use showFlipperMessage from flipper_design_system:"
  echo "$hits"
  exit 1
fi
echo "OK: no raw SnackBar("
