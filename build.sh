#!/bin/bash
#
# Backport Debian's OpenSSH packaging to an older suite.
#
# Takes the source package currently in `sid`, adds a backport changelog entry
# and rebuilds it against the target suite's libraries inside this container.
# Both the binary packages and the (patched) source package are produced, so a
# release is self-contained and GPL compliant.
#
# Usage: build.sh [VERSION]
#
# Environment:
#   SUITE            source suite to take the packaging from   (default: sid)
#   DIST             target suite / changelog distribution     (default: trixie)
#   VERSION_SUFFIX   appended to the upstream Debian version   (default: ~bpo13+1)
#   OUT              directory for the resulting artifacts     (default: /out)
#   BUILD_PROFILES   dpkg build profiles                       (default: noudeb pkg.openssh.nognome)
#   RUN_TESTS        1 to run upstream tests, 0 to skip        (default: 1)
#   WITH_DBGSYM      1 to build debug symbol packages          (default: 0)
#   SOURCE_PACKAGE   1 to rebuild the source package as well   (default: 1)
set -euo pipefail

SUITE="${SUITE:-sid}"
DIST="${DIST:-trixie}"
VERSION_SUFFIX="${VERSION_SUFFIX-~bpo13+1}"
OUT="${OUT:-/out}"
BUILD_PROFILES="${BUILD_PROFILES:-noudeb pkg.openssh.nognome}"
RUN_TESTS="${RUN_TESTS:-1}"
WITH_DBGSYM="${WITH_DBGSYM:-0}"
SOURCE_PACKAGE="${SOURCE_PACKAGE:-1}"

POOL="https://deb.debian.org/debian/pool/main/o/openssh"
WORK="${WORK:-/work/build}"

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

if [ -z "${1:-}" ]; then
    log "Resolving highest openssh version in ${SUITE}"
    VERSION="$(curl -fsS https://sources.debian.org/api/src/openssh/ \
        | jq -r --arg s "$SUITE" \
            '.versions[] | select(.suites | index($s)) | .version' \
        | sort -V | tail -1)"
else
    VERSION="$1"
fi
[ -n "$VERSION" ] || { echo "could not determine a version for suite ${SUITE}" >&2; exit 1; }

# 1:10.6p2-1 -> base=10.6p2-1  upstream=10.6p2  revision=1
BASE="${VERSION#*:}"
UPSTREAM="${BASE%-*}"
BACKPORT_VERSION="${VERSION}${VERSION_SUFFIX}"

log "Backporting openssh ${VERSION} (${SUITE}) -> ${BACKPORT_VERSION} (${DIST})"

mkdir -p "$WORK"
cd "$WORK"
rm -rf src src-source

log "Downloading source package from the Debian archive"
for f in "openssh_${UPSTREAM}.orig.tar.xz" \
         "openssh_${BASE}.debian.tar.xz" \
         "openssh_${BASE}.dsc"; do
    curl -fsSLO "${POOL}/${f}"
done

log "Unpacking source"
dpkg-source -x "openssh_${BASE}.dsc" src

if [ -n "$VERSION_SUFFIX" ]; then
    log "Adding backport changelog entry ${BACKPORT_VERSION}"
    export DEBEMAIL="${DEBEMAIL:-OpenSSH Backport Builder <backport@invalid>}"
    export DEBFULLNAME="${DEBFULLNAME:-OpenSSH Backport Builder}"
    ( cd src && dch --newversion "$BACKPORT_VERSION" --force-bad-version \
        --distribution "$DIST" \
        "No-changes rebuild of ${VERSION} for ${DIST}." )
fi

if [ "$SOURCE_PACKAGE" = 1 ]; then
    : # deferred until build dependencies are installed, see below
fi

log "Installing build dependencies from debian/control"
apt-get update -qq
cd src
mk-build-deps --install --remove \
    -t 'apt-get -q -y -o Debug::pkgProblemResolver=yes --no-install-recommends' \
    debian/control

if [ "$SOURCE_PACKAGE" = 1 ]; then
    log "Rebuilding the source package with the backport changelog"
    cd "$WORK"
    cp -a src src-source
    ( cd src-source && dpkg-buildpackage -S -us -uc )
    cd "$WORK/src"
fi

export DEB_BUILD_PROFILES="$BUILD_PROFILES"
DEB_BUILD_OPTIONS="parallel=$(nproc)"
[ "$RUN_TESTS" = 1 ] || DEB_BUILD_OPTIONS="$DEB_BUILD_OPTIONS nocheck"
[ "$WITH_DBGSYM" = 1 ] || DEB_BUILD_OPTIONS="$DEB_BUILD_OPTIONS noautodbgsym"
export DEB_BUILD_OPTIONS

log "Building (DEB_BUILD_OPTIONS=${DEB_BUILD_OPTIONS}, profiles=${DEB_BUILD_PROFILES})"
dpkg-buildpackage -b -us -uc

log "Collecting artifacts"
mkdir -p "$OUT"
rm -f "$OUT"/*.deb "$OUT"/*.dsc "$OUT"/*.buildinfo "$OUT"/*.changes \
      "$OUT"/*.tar.* "$OUT"/SHA256SUMS "$OUT"/build-info.txt
for f in "$WORK"/*.deb "$WORK"/*.dsc "$WORK"/*.debian.tar.* \
         "$WORK"/*.orig.tar.* "$WORK"/*.buildinfo "$WORK"/*.changes; do
    [ -e "$f" ] || continue
    case "$(basename "$f")" in
        # the pristine Debian source package is only an input, not a result
        "openssh_${BASE}.dsc"|"openssh_${BASE}.debian.tar."*) continue ;;
        *build-deps*) continue ;;
    esac
    cp -v "$f" "$OUT"/
done

# Human readable record of what was built, how, and from which source package.
{
    echo "# openssh ${BACKPORT_VERSION} for ${DIST}"
    echo "# source package: ${VERSION} from ${SUITE}"
    echo "# arch: $(dpkg --print-architecture)"
    echo "# built: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "# source .dsc sha256: $(sha256sum "${WORK}/openssh_${BASE}.dsc" | cut -d' ' -f1)"
    echo "# DEB_BUILD_OPTIONS=${DEB_BUILD_OPTIONS}"
    echo "# DEB_BUILD_PROFILES=${DEB_BUILD_PROFILES}"
    echo
    head -n 30 "$WORK/src/debian/changelog"
} > "$OUT/build-info.txt"

cd "$OUT"
shopt -s nullglob
sums=( ./*.deb ./*.dsc ./*.changes ./*.tar.* )
sha256sum "${sums[@]}" > SHA256SUMS

log "Done"
ls -l "$OUT"
