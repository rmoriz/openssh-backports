# openssh-backports

Backport der OpenSSH-Pakete aus Debian **unstable (sid)** nach Debian **trixie
(13)**, gebaut in einem Container und automatisch als GitHub-Release
veröffentlicht.

Hintergrund: trixie liefert `openssh` 1:10.0p1, trixie-backports 1:10.3p1, sid
ist bereits bei 1:10.6p2. Dieses Repo nimmt die jeweils aktuelle
Debian-Packaging-Beschreibung aus sid, hängt einen Backport-Changelog-Eintrag an
und baut sie unverändert gegen die trixie-Bibliotheken. Es werden keine Patches
entfernt oder eigene Build-Flags gesetzt – die `debian/rules`, Build-Depends,
Patches und Maintainer-Skripte sind 1:1 die aus sid.

## Installation

Die Releases enthalten `openssh-client`, `openssh-common`, `openssh-server`,
`openssh-sftp-server`, `ssh` (Metapaket) für **amd64** und **arm64** sowie das
komplette Quellpaket.

```sh
TAG=openssh-10.6p2-1_bpo13+1
gh release download "$TAG" -R rmoriz/openssh-backports
sha256sum -c SHA256SUMS
sudo apt install ./openssh-client_*.deb ./openssh-common_*.deb \
                 ./openssh-server_*.deb ./openssh-sftp-server_*.deb ./ssh_*.deb
```

`apt install ./datei.deb` löst die Abhängigkeiten aus trixie selbst auf, ein
Repo-Eintrag ist nicht nötig (und die Pakete sind nicht signiert).

### Ohne `gh`, nur mit curl

Lädt alle Assets des neuesten Releases (oder des angegebenen Tags) und prüft sie
gegen `SHA256SUMS`. Braucht nur `curl`, `grep`, `sed` und `sha256sum`:

```sh
#!/bin/sh
# OpenSSH-Backport-Pakete ohne "gh" herunterladen und pruefen.
set -eu

REPO=rmoriz/openssh-backports
TAG="${1:-}"                    # weglassen = neuestes Release

if [ -n "$TAG" ]; then
    api="https://api.github.com/repos/$REPO/releases/tags/$TAG"
else
    api="https://api.github.com/repos/$REPO/releases/latest"
fi

dir="openssh-backport${TAG:+_$TAG}"
mkdir -p "$dir"
cd "$dir"

# Ohne Token limitiert GitHub die API auf 60 Anfragen/Stunde und IP.
urls=$(curl -fsSL --retry 3 "$api" \
    | grep -o '"browser_download_url": *"[^"]*"' \
    | sed 's/.*"\(https[^"]*\)"/\1/')
[ -n "$urls" ] || { echo "keine Assets gefunden: $api" >&2; exit 1; }

for url in $urls; do
    # In der API-URL ist '+' als %2B kodiert; als Dateiname brauchen wir '+'.
    name=$(printf '%s\n' "${url##*/}" | sed 's/%2B/+/g')
    echo ">>> $name"
    curl -fsSL --retry 3 -o "$name" "$url"
done

sha256sum -c SHA256SUMS || {
    echo "Pruefsummen stimmen nicht, Abbruch" >&2
    exit 1
}

echo
echo "Installieren:"
echo "  sudo apt install ./openssh-client_*.deb ./openssh-common_*.deb \\"
echo "                   ./openssh-server_*.deb ./openssh-sftp-server_*.deb ./ssh_*.deb"
```

Aufruf: `sh download.sh` für das neueste Release, oder
`sh download.sh openssh-10.6p2-1_bpo13+1` für eine bestimmte Version.

Release-Assets verwenden `_` statt `~` im Dateinamen, weil GitHub `~` in
Assetnamen umschreibt. Die Paketversion in den `.deb` ist davon unberührt und
lautet weiterhin `1:10.6p2-1~bpo13+1`. Das vollständige Quellpaket (`.dsc`,
`.debian.tar.xz`, `.orig.tar.xz`) liegt als `openssh_*_source.tar.xz` dabei und
lässt sich nach dem Entpacken direkt mit `dpkg-source -x` benutzen.

Die Versionsnummer ist die sid-Version plus `~bpo13+1`, sortiert also korrekt
über trixies 1:10.0p1 und über trixie-backports 1:10.3p1. Ein Upgrade aus dem
Stock-trixie funktioniert inklusive der Paketaufteilung (`ssh-keygen` wandert
nach `openssh-common`); genau das prüft die Pipeline vor jedem Release.

## Wie es gebaut wird

`build.sh` läuft im Container (`Dockerfile`, Basis `debian:trixie`) und macht:

1. höchste `openssh`-Version in sid ermitteln (oder per Argument vorgeben)
2. `.dsc`, `.orig.tar.xz`, `.debian.tar.xz` aus dem Debian-Pool laden
3. mit `dpkg-source -x` entpacken
4. per `dch` eine Backport-Changelog-Version `…~bpo13+1` setzen
5. Build-Depends aus `debian/control` via `mk-build-deps` installieren
6. `dpkg-buildpackage -b` inkl. der upstream Unit- und Compat-Tests
7. zusätzlich das gepatchte Quellpaket neu bauen (GPL-Konformität,
   Reproduzierbarkeit)

Die CI (`.github/workflows/build.yml`) macht daraus:

- `ubuntu-26.04` (amd64) und `ubuntu-26.04-arm` (arm64) bauen nativ, kein QEMU
- Installations-Test in einem frischen `debian:trixie`: Stock-OpenSSH
  installieren, dann **alle** gebauten Pakete (inkl. `openssh-tests`) per `apt`
  darüberinstallieren, Versions- und Status-Assertions pro Paket,
  `dpkg --audit`/`apt-get check`, `sshd -t`, echter SSH-Login und SFTP-Transfer
- ein Release pro sid-Version, Tag `openssh-<version>_bpo13+1` (`~` ist in
  git-Refs nicht erlaubt)
- täglicher Cron: erscheint in sid eine neue Version (z. B. ein
  Security-Update), wird automatisch ein neues Release gebaut; ohne neue
  Version passiert nichts

## Lokal bauen

```sh
docker build -t openssh-backport:trixie .
mkdir -p out
docker run --rm -v "$PWD/out:/out" -v "$PWD/build.sh:/work/build.sh:ro" \
  -e OUT=/out openssh-backport:trixie bash /work/build.sh
ls -l out
```

Ohne Argument wird die aktuelle sid-Version genommen. Eine bestimmte Version:

```sh
docker run --rm -v "$PWD/out:/out" -v "$PWD/build.sh:/work/build.sh:ro" \
  -e OUT=/out openssh-backport:trixie bash /work/build.sh 1:10.6p2-1
```

Optionen (Environment, siehe Kopf von `build.sh`):

| Variable | Default | Bedeutung |
|---|---|---|
| `SUITE` | `sid` | Quellsuite für das Packaging |
| `DIST` | `trixie` | Zielsuite (Changelog-Distribution) |
| `VERSION_SUFFIX` | `~bpo13+1` | Suffix der Backport-Version |
| `OUT` | `/out` | Ausgabeverzeichnis |
| `BUILD_PROFILES` | `noudeb pkg.openssh.nognome` | udebs und ssh-askpass-gnome aus |
| `RUN_TESTS` | `1` | upstream Tests (`nocheck` wenn `0`) |
| `WITH_DBGSYM` | `0` | Debug-Symbole |
| `SOURCE_PACKAGE` | `1` | Quellpaket mitbauen |

## Grenzen

- Kein offizielles Debian- oder Ubuntu-Paket, keine Signatur, kein
  apt-Repository mit InRelease – nur Release-Assets plus `SHA256SUMS`.
- Keine Garantie, dass eine sid-Version unter trixie baut. Die Pipeline schlägt
  dann fehl; im Log steht der Grund (typisch: neues Build-Depends, das es in
  trixie noch nicht gibt).
- `ssh-askpass-gnome` und die `-dbgsym`-Pakete werden standardmäßig nicht
  gebaut; per Workflow-Input bzw. `WITH_DBGSYM=1` aktivierbar.
