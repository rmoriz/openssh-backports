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
