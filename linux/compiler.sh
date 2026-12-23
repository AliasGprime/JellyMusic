#!/usr/bin/env bash
# Compile JellyMusic pour Linux et prépare les fichiers à publier :
# JellyMusic-Linux.tar.gz, son empreinte (.sha256) et installer-linux.sh.
#
#   bash linux/compiler.sh DOSSIER_DE_TRAVAIL DOSSIER_DES_PAQUETS [OPTIONS]
#
# À lancer sur Arch Linux ou CachyOS (ou dans WSL), avec Flutter et :
#   pacman -S --needed clang cmake ninja pkgconf gtk3 mpv
# Les sources sont copiées dans le dossier de travail : celles-ci ne sont
# pas modifiées.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
work="$1"
out="$2"
export PUB_CACHE="$work/pub-cache"
mkdir -p "$work/src" "$out"
rm -rf "$work/src/lib" "$work/src/linux" "$work/src/test"
tar -C "$src" --exclude=linux/flutter/ephemeral -cf - \
  lib linux test pubspec.yaml pubspec.lock analysis_options.yaml .metadata |
  tar -C "$work/src" -xf -
cd "$work/src"
flutter pub get --enforce-lockfile | tail -1
flutter build linux --release "${@:3}" 2>&1 | tail -15

rm -rf "$work/paquet"
dir="$work/paquet/JellyMusic"
mkdir -p "$dir"
cp -r build/linux/x64/release/bundle/. linux/paquet/. "$dir/"
cp "$src/linux/jellymusic.png" "$dir/jellymusic.png"
find "$dir" -type f -exec chmod 644 {} +
chmod 755 "$dir/jellymusic" "$dir/desinstaller.sh"
pack=JellyMusic-Linux.tar.gz
tar -C "$work/paquet" --sort=name --owner=0 --group=0 --numeric-owner \
  -czf "$out/$pack" JellyMusic
(cd "$out" && sha256sum "$pack" >"$pack.sha256")
cp "$src/linux/installer-linux.sh" "$out/"
ls -l "$out/$pack"
