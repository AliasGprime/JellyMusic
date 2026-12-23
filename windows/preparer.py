"""Prépare la version portable à publier : JellyMusic-Windows.zip.

    flutter build windows --release
    python windows/preparer.py DOSSIER_DES_PAQUETS
"""
import os
import sys
import zipfile

racine = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
source = os.path.join(racine, "build", "windows", "x64", "runner", "Release")
sortie = os.path.join(sys.argv[1], "JellyMusic-Windows.zip")

if not os.path.exists(os.path.join(source, "JellyMusic.exe")):
    sys.exit("Lancez d'abord : flutter build windows --release")

os.makedirs(sys.argv[1], exist_ok=True)
with zipfile.ZipFile(sortie, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for dossier, _, fichiers in os.walk(source):
        for f in sorted(fichiers):
            if f.endswith((".old", ".pdb", ".lib", ".exp")):
                continue
            chemin = os.path.join(dossier, f)
            z.write(chemin, "JellyMusic/" + os.path.relpath(chemin, source).replace(os.sep, "/"))
    with open(os.path.join(racine, "windows", "LISEZMOI-WINDOWS.txt"), encoding="utf-8") as f:
        texte = f.read()
    z.writestr("JellyMusic/LISEZMOI.txt", b"\xef\xbb\xbf" + texte.replace("\n", "\r\n").encode())
print(sortie, os.path.getsize(sortie))
