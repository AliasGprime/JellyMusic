#!/usr/bin/env bash
# Enlève JellyMusic installé par installer-linux.sh. mpv et GTK restent.
set -euo pipefail
main() {
  local app=app.jellymusic
  local data="${XDG_DATA_HOME:-$HOME/.local/share}"
  rm -rf "$data/JellyMusic" "$data/JellyMusic.old" "$data/JellyMusic.new"
  rm -f "$data/applications/$app.desktop" \
    "$data/icons/hicolor/512x512/apps/$app.png" "$HOME/.local/bin/jellymusic"
  update-desktop-database "$data/applications" 2>/dev/null || true
  echo "JellyMusic est enlevé. Vos réglages et vos chansons téléchargées sont"
  echo "encore dans $data/$app"
  echo "(effacez ce dossier pour tout oublier, connexion comprise)."
}
main
