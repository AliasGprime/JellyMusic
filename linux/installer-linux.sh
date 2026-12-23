#!/usr/bin/env bash
# Installe (ou met à jour) JellyMusic sur CachyOS, Arch Linux et dérivés :
#
#   curl -fsSL https://github.com/AliasGprime/JellyMusic/releases/latest/download/installer-linux.sh | bash
#
# Tout va dans le dossier personnel (~/.local) ; le mot de passe n'est
# demandé que s'il manque le lecteur mpv ou GTK 3.
set -euo pipefail

main() {
  local app=app.jellymusic
  local data="${XDG_DATA_HOME:-$HOME/.local/share}"
  local dir="$data/JellyMusic"
  # JELLYMUSIC_SOURCE : autre adresse, pour essayer un paquet avant de le
  # publier.
  local source="${JELLYMUSIC_SOURCE:-https://github.com/AliasGprime/JellyMusic/releases/latest/download}"
  local pack=JellyMusic-Linux.tar.gz

  dire() { printf '\n\033[1;36m%s\033[0m\n' "$*"; }
  arret() { printf '\n\033[1;31m%s\033[0m\n' "$*" >&2; exit 1; }

  [ "$(id -u)" -ne 0 ] || arret "Lancez cette commande sans sudo, avec votre compte habituel."
  [ "$(uname -m)" = x86_64 ] || arret "JellyMusic demande un ordinateur 64 bits (x86_64)."
  command -v pacman >/dev/null || arret "Cet installateur est prévu pour CachyOS et Arch Linux (pacman introuvable)."

  # 1. Le lecteur mpv et GTK 3, s'ils manquent.
  local manque=() p
  for p in mpv gtk3; do
    # -T accepte aussi un paquet qui en remplace un autre (mpv-git…).
    pacman -T "$p" >/dev/null || manque+=("$p")
  done
  if [ "${#manque[@]}" -gt 0 ]; then
    dire "Installation de : ${manque[*]} (votre mot de passe peut être demandé)"
    sudo pacman -S --needed --noconfirm "${manque[@]}" ||
      arret "Échec. Mettez d'abord le système à jour (sudo pacman -Syu), puis relancez la commande."
  fi

  # 2. Téléchargement et vérification.
  local tmp
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  dire "Téléchargement de JellyMusic"
  curl -fsSL -o "$tmp/$pack.sha256" "$source/$pack.sha256" &&
    curl -fL --progress-bar -o "$tmp/$pack" "$source/$pack" ||
    arret "Téléchargement impossible. Vérifiez la connexion Internet, puis relancez la commande."
  (cd "$tmp" && sha256sum -c --quiet "$pack.sha256") ||
    arret "Le fichier téléchargé est abîmé. Relancez la commande."

  # 3. La nouvelle version est préparée à côté, puis prend la place de
  # l'ancienne.
  mkdir -p "$data"
  rm -rf "$dir.new" "$dir.old"
  mkdir "$dir.new"
  tar -xzf "$tmp/$pack" -C "$dir.new" --strip-components=1
  [ -x "$dir.new/jellymusic" ] || arret "Le fichier téléchargé ne contient pas JellyMusic."
  if [ -d "$dir" ]; then mv "$dir" "$dir.old"; fi
  mv "$dir.new" "$dir"
  rm -rf "$dir.old"

  # 4. Menu des applications, icône et commande « jellymusic ».
  mkdir -p "$data/applications" "$data/icons/hicolor/512x512/apps" "$HOME/.local/bin"
  cp "$dir/jellymusic.png" "$data/icons/hicolor/512x512/apps/$app.png"
  cat >"$data/applications/$app.desktop" <<FIN
[Desktop Entry]
Type=Application
Name=JellyMusic
Comment=La musique de votre serveur Jellyfin
Exec="$dir/jellymusic"
Icon=$app
Terminal=false
Categories=AudioVideo;Audio;Player;
StartupWMClass=$app
FIN
  ln -sfn "$dir/jellymusic" "$HOME/.local/bin/jellymusic"
  update-desktop-database "$data/applications" 2>/dev/null || true
  gtk-update-icon-cache -qtf "$data/icons/hicolor" 2>/dev/null || true

  # 5. Vérification : toutes les bibliothèques sont-elles là ?
  local absents
  absents="$(ldd "$dir/jellymusic" "$dir"/lib/*.so 2>/dev/null | grep 'not found' | sort -u || true)"
  if [ -n "$absents" ]; then
    echo "$absents" >&2
    arret "JellyMusic est installé, mais il manque des éléments du système. Faites « sudo pacman -Syu », puis relancez la commande."
  fi

  dire "JellyMusic est installé. Il est dans le menu des applications."
  echo "Pour l'enlever : bash '$dir/desinstaller.sh'"
}

# Tout est dans une fonction : rien ne se lance si le téléchargement du
# script est coupé en route.
main "$@"
