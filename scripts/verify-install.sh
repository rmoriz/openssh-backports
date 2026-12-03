#!/bin/bash
#
# Runs inside a clean debian:trixie container with the freshly built .deb files
# mounted at /debs. Upgrades the distribution's stock OpenSSH to the backport,
# installs *every* package produced from the source (including openssh-tests),
# proves that all dependencies resolve and that client, server and sftp-server
# actually work.
#
# Usage: verify-install.sh UPSTREAM_VERSION   (e.g. 10.6p2)
set -euo pipefail

EXPECT="${1:?usage: verify-install.sh <expected upstream version, e.g. 10.6p2>}"
SKIP_STOCK="${SKIP_STOCK:-0}"
export DEBIAN_FRONTEND=noninteractive

step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
fail() { printf 'FAILED: %s\n' "$*" >&2; exit 1; }

shopt -s nullglob
debs=(/debs/*.deb)
[ "${#debs[@]}" -gt 0 ] || fail "no .deb files in /debs"

if [ "$SKIP_STOCK" = 0 ]; then
    step "Installing the distribution's stock OpenSSH"
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends openssh-client openssh-server
    STOCK="$(ssh -V 2>&1)"
    echo "stock:   ${STOCK}"
else
    step "Pristine container: no OpenSSH installed beforehand"
    apt-get update -qq
fi

step "Packages to install"
for d in "${debs[@]}"; do
    printf '  %-22s %s\n' "$(dpkg-deb -f "$d" Package)" "$(dpkg-deb -f "$d" Version)"
done

step "Installing every backport package (dependencies from trixie, recommends included)"
apt-get install -y "${debs[@]}"

NEW="$(ssh -V 2>&1)"
echo "backport: ${NEW}"

step "Checking that every package is installed in the built version"
for d in "${debs[@]}"; do
    pkg="$(dpkg-deb -f "$d" Package)"
    want="$(dpkg-deb -f "$d" Version)"
    state="$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)"
    have="$(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null || true)"
    [ "$state" = "install ok installed" ] || fail "$pkg is not installed (status: ${state:-missing})"
    [ "$have" = "$want" ] || fail "$pkg has version $have, expected $want"
    printf '  ok  %-22s %s\n' "$pkg" "$have"
done

step "Checking for broken packages or unsatisfied dependencies"
dpkg --audit
apt-get check -q
if dpkg -l | grep -E '^i[^i]' ; then
    fail "packages are not fully installed"
fi
if apt-get install -s -f 2>&1 | grep -q '^The following additional packages'; then
    fail "dependencies still need fixing"
fi

step "Checking versions"
grep -q "OpenSSH_${EXPECT}" <<<"$NEW" || fail "expected OpenSSH_${EXPECT}, got: $NEW"
if [ "$SKIP_STOCK" = 0 ]; then
    [ "$STOCK" != "$NEW" ] || fail "version did not change after upgrade"
fi
[ -x /usr/lib/openssh/regress/run-tests ] || fail "openssh-tests did not install its test runner"

step "Validating sshd configuration"
mkdir -p /run/sshd
ssh-keygen -A >/dev/null
/usr/sbin/sshd -t

step "End-to-end login and sftp transfer against the new sshd"
ssh-keygen -q -t ed25519 -N '' -f /root/testkey
mkdir -p /root/.ssh && chmod 700 /root/.ssh
cat /root/testkey.pub >> /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys

/usr/sbin/sshd -D -p 2222 -o ListenAddress=127.0.0.1 &
SSHD_PID=$!
trap 'kill $SSHD_PID 2>/dev/null || true' EXIT
for _ in $(seq 1 30); do
    (exec 3<>/dev/tcp/127.0.0.1/2222) 2>/dev/null && break
    sleep 0.2
done

SSH_OPTS=(-p 2222 -i /root/testkey -o StrictHostKeyChecking=no
          -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR)

OUT="$(ssh "${SSH_OPTS[@]}" root@127.0.0.1 'echo login-ok; ssh -V 2>&1')"
grep -q 'login-ok' <<<"$OUT" || fail "login failed: $OUT"
grep -q "OpenSSH_${EXPECT}" <<<"$OUT" || fail "server is not the backport: $OUT"

echo 'sftp-roundtrip' > /root/upload.txt
# sftp uses -P for the port, unlike ssh's -p.
sftp -P 2222 -i /root/testkey -o StrictHostKeyChecking=no \
     -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR \
     root@127.0.0.1 <<'EOF'
get /root/upload.txt /tmp/download.txt
EOF
grep -q 'sftp-roundtrip' /tmp/download.txt || fail "sftp transfer failed"
# The sftp-server we just used must come from the backport package.
dpkg -S /usr/lib/openssh/sftp-server

step "Success: all $((${#debs[@]})) packages installed, OpenSSH ${EXPECT} works on trixie"
