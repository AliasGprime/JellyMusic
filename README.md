# JellyMusic

Lecteur de musique pour votre serveur [Jellyfin](https://jellyfin.org), sur
Android, Windows, Linux et dans le navigateur : bibliothèque, genres,
playlists, téléchargements pour écouter hors connexion, égaliseur, fondu
enchaîné, choix de la qualité.

Au premier lancement, entrez l'adresse de votre serveur, votre nom
d'utilisateur et votre mot de passe.

## Installer

### CachyOS, Arch Linux

Une seule commande, avec votre compte habituel (sans `sudo`) :

```sh
curl -fsSL https://github.com/AliasGprime/JellyMusic/releases/latest/download/installer-linux.sh | bash
```

JellyMusic arrive dans le menu des applications. Le mot de passe n'est demandé
que s'il manque `mpv` ou `gtk3`. La même commande sert à réinstaller.

Pour l'enlever :

```sh
bash ~/.local/share/JellyMusic/desinstaller.sh
```

### Windows 10 et 11

Rien à installer : téléchargez
[JellyMusic-Windows.zip](https://github.com/AliasGprime/JellyMusic/releases/latest/download/JellyMusic-Windows.zip),
décompressez-le où vous voulez et lancez `JellyMusic.exe`.

### Android

Téléchargez le fichier `.apk` de la
[dernière version](https://github.com/AliasGprime/JellyMusic/releases/latest)
et ouvrez-le.

### Site web

Compilez la version web (voir plus bas) et copiez le contenu de `build/web`
sur votre serveur web. Un fichier `serveur.txt` à côté de la page impose
l'adresse du serveur Jellyfin.

Les applications Android, Windows et Linux proposent elles-mêmes les mises à
jour.

## Compiler

Avec [Flutter](https://flutter.dev) :

```sh
flutter build apk --release
flutter build web --release --no-web-resources-cdn
flutter build windows --release && python windows/preparer.py dist
bash linux/compiler.sh /tmp/jellymusic dist   # sur Arch ou CachyOS
```

Sous Windows et Linux, la musique est lue par [mpv](https://mpv.io) (libmpv).
