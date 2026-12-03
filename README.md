# openssh-backports

Backport of the OpenSSH packages from Debian **unstable (sid)** to Debian
**trixie (13)**, built in a container and published automatically as a GitHub
release.

Background: trixie ships `openssh` 1:10.0p1, trixie-backports 1:10.3p1, and sid
is already at 1:10.6p2. This repo takes the current Debian packaging
description from sid, appends a backport changelog entry, and builds it
unchanged against the trixie libraries. No patches are removed and no custom
build flags are set – the `debian/rules`, build dependencies, patches, and
maintainer scripts are the ones from sid, 1:1.

## Installation

The releases contain `openssh-client`, `openssh-common`, `openssh-server`,
`openssh-sftp-server`, and `ssh` (metapackage) for **amd64** and **arm64**, plus
the complete source package.

amd64 and arm64 packages live in the same release and have identical names
apart from the architecture suffix (`…_amd64.deb` / `…_arm64.deb`). A pattern
such as `./openssh-client_*.deb` therefore matches both architectures, and
`apt` will then also pick up the foreign package and abort with a conflict.
That is why you should include your own architecture in the filename:

```sh
TAG=openssh-10.6p2-1_bpo13+1
arch=$(dpkg --print-architecture)   # amd64 or arm64
gh release download "$TAG" -R rmoriz/openssh-backports
sha256sum -c SHA256SUMS
sudo apt install ./openssh-client_*_${arch}.deb ./openssh-common_*_${arch}.deb \
                 ./openssh-server_*_${arch}.deb ./openssh-sftp-server_*_${arch}.deb \
                 ./ssh_*_${arch}.deb
```

`apt install ./file.deb` resolves the dependencies from trixie itself; no repo
entry is needed (and the packages are not signed).

### Without `gh`, just curl

Downloads all assets of the latest release (or the specified tag) and verifies
them against `SHA256SUMS`. Only needs `curl`, `grep`, `sed`, `sha256sum`, and
`dpkg`. The same script ships with this repo as [`download.sh`](download.sh):

```sh
#!/bin/sh
# Download and verify OpenSSH backport packages without "gh".
set -eu

REPO=rmoriz/openssh-backports
TAG="${1:-}"                    # omit = latest release
arch=$(dpkg --print-architecture)   # amd64 or arm64
case "$arch" in
    amd64|arm64) ;;
    *) echo "no backport packages for architecture $arch (amd64, arm64 only)" >&2
       exit 1 ;;
esac

if [ -n "$TAG" ]; then
    api="https://api.github.com/repos/$REPO/releases/tags/$TAG"
else
    api="https://api.github.com/repos/$REPO/releases/latest"
fi

dir="openssh-backport${TAG:+_$TAG}"
mkdir -p "$dir"
cd "$dir"

# Without a token, GitHub limits the API to 60 requests/hour and IP.
urls=$(curl -fsSL --retry 3 "$api" \
    | grep -o '"browser_download_url": *"[^"]*"' \
    | sed 's/.*"\(https[^"]*\)"/\1/')
[ -n "$urls" ] || { echo "no assets found: $api" >&2; exit 1; }

# The release contains the packages for both architectures. Everything is
# downloaded so the checksums can be verified completely; below only what
# matches the local architecture is installed.
for url in $urls; do
    # In the API URL '+' is encoded as %2B; as a filename we need '+'.
    name=$(printf '%s\n' "${url##*/}" | sed 's/%2B/+/g')
    echo ">>> $name"
    curl -fsSL --retry 3 -o "$name" "$url"
done

sha256sum -c SHA256SUMS || {
    echo "checksums do not match, aborting" >&2
    exit 1
}

echo
echo "Install:"
echo "  cd $dir"
echo "  sudo apt install ./openssh-client_*_${arch}.deb ./openssh-common_*_${arch}.deb \\"
echo "                   ./openssh-server_*_${arch}.deb ./openssh-sftp-server_*_${arch}.deb \\"
echo "                   ./ssh_*_${arch}.deb"
```

Usage: `sh download.sh` for the latest release, or
`sh download.sh openssh-10.6p2-1_bpo13+1` for a specific version.

Release assets use `_` instead of `~` in filenames because GitHub rewrites `~`
in asset names. The package version inside the `.deb` is unaffected and remains
`1:10.6p2-1~bpo13+1`. The complete source package (`.dsc`,
`.debian.tar.xz`, `.orig.tar.xz`) is included as `openssh_*_source.tar.xz` and
can be used directly with `dpkg-source -x` after extraction.

The version number is the sid version plus `~bpo13+1`, so it sorts correctly
above trixie's 1:10.0p1 and above trixie-backports' 1:10.3p1. An upgrade from
stock trixie works, including the package split (`ssh-keygen` moves to
`openssh-common`); the pipeline verifies exactly that before every release.

## How it is built

`build.sh` runs in the container (`Dockerfile`, base `debian:trixie`) and does:

1. determine the highest `openssh` version in sid (or take it from an argument)
2. download `.dsc`, `.orig.tar.xz`, `.debian.tar.xz` from the Debian pool
3. extract with `dpkg-source -x`
4. set a backport changelog version `…~bpo13+1` via `dch`
5. install the build dependencies from `debian/control` via `mk-build-deps`
6. `dpkg-buildpackage -b` including the upstream unit and compat tests
7. additionally rebuild the patched source package (GPL compliance,
   reproducibility)

The CI (`.github/workflows/build.yml`) turns this into:

- `ubuntu-26.04` (amd64) and `ubuntu-26.04-arm` (arm64) build natively, no QEMU
- install test in fresh `debian:trixie` containers: once as an upgrade from
  stock OpenSSH, once in a container without any OpenSSH. In both cases **all**
  built packages (including `openssh-tests`) are installed via `apt`, followed
  by version/status assertions per package, `dpkg --audit`/`apt-get check`,
  `sshd -t`, a real SSH login, and an SFTP transfer
- one release per sid version, tag `openssh-<version>_bpo13+1` (`~` is not
  allowed in git refs)
- daily cron: if a new version appears in sid (e.g. a security update), a new
  release is built automatically; if there is no new version, nothing happens

## Building locally

```sh
docker build -t openssh-backport:trixie .
mkdir -p out
docker run --rm -v "$PWD/out:/out" -v "$PWD/build.sh:/work/build.sh:ro" \
  -e OUT=/out openssh-backport:trixie bash /work/build.sh
ls -l out
```

Without an argument the current sid version is used. A specific version:

```sh
docker run --rm -v "$PWD/out:/out" -v "$PWD/build.sh:/work/build.sh:ro" \
  -e OUT=/out openssh-backport:trixie bash /work/build.sh 1:10.6p2-1
```

Options (environment, see the top of `build.sh`):

| Variable | Default | Meaning |
|---|---|---|
| `SUITE` | `sid` | Source suite for the packaging |
| `DIST` | `trixie` | Target suite (changelog distribution) |
| `VERSION_SUFFIX` | `~bpo13+1` | Suffix of the backport version |
| `OUT` | `/out` | Output directory |
| `BUILD_PROFILES` | `noudeb pkg.openssh.nognome` | udebs and ssh-askpass-gnome off |
| `RUN_TESTS` | `1` | upstream tests (`nocheck` if `0`) |
| `WITH_DBGSYM` | `0` | debug symbols |
| `SOURCE_PACKAGE` | `1` | also build the source package |

## Limitations

- Not an official Debian or Ubuntu package, no signature, no apt repository with
  InRelease – only release assets plus `SHA256SUMS`.
- No guarantee that a sid version builds on trixie. If it does not, the pipeline
  fails and the log states why (typically: a new build dependency that does not
  exist in trixie yet).
- `ssh-askpass-gnome` and the `-dbgsym` packages are not built by default; they
  can be enabled via a workflow input or `WITH_DBGSYM=1`.
