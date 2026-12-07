#!/usr/bin/env bash
# Renders the app headlessly (Rune's --snap) into apps/apple/screens/, to look at after a change.
# Without a login it renders the Connect screen; with LOFU_SERVER and LOFU_TOKEN set it syncs that
# server and renders the library, a phone's Library page and the settings, light and dark.
set -euo pipefail
cd "$(dirname "$0")"
cargo build --bin lofu --quiet
# Cargo's target directory (a config or CARGO_TARGET_DIR can move it from ./target).
target_dir=$(cargo metadata --format-version 1 --no-deps | python3 -c 'import json, sys; print(json.load(sys.stdin)["target_directory"])')
out=screens
mkdir -p "$out"
dirs=$(mktemp -d)
snap() { RUNE_DIRS_ROOT="$dirs" "$target_dir/debug/lofu" "$@" 2>/dev/null | tail -0; }
if [ -n "${LOFU_SERVER:-}" ] && [ -n "${LOFU_TOKEN:-}" ]; then
  for theme in light dark; do
    snap --realtime --snap "$out/library-$theme.png" --at 8 --size 1180x780 --theme "$theme"
    snap --realtime --scene cards --snap "$out/cards-$theme.png" --at 8 --size 1180x780 --theme "$theme"
    snap --realtime --snap "$out/phone-$theme.png" --at 8 --size 402x874 --scale 3 --theme "$theme"
  done
  snap --realtime --scene settings --snap "$out/settings.png" --at 8 --size 1180x780
else
  for theme in light dark; do
    (unset LOFU_SERVER LOFU_TOKEN; snap --realtime --snap "$out/connect-$theme.png" --at 2 --size 1180x780 --theme "$theme")
    (unset LOFU_SERVER LOFU_TOKEN; snap --realtime --snap "$out/connect-phone-$theme.png" --at 2 --size 402x874 --scale 3 --theme "$theme")
  done
fi
rm -rf "$dirs"
ls "$out"
