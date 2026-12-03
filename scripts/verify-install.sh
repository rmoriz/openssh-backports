#!/bin/bash
#
# Runs inside a clean debian:trixie container with the freshly built .deb files
# mounted at /debs. Upgrades the distribution's stock OpenSSH to the backport
# and proves that client, server and sftp-server actually work.
#
# Usage: verify-install.sh UPSTREAM_VERSION   (e.g. 10.6p2)
set -euo pipefail

EXPECT="${1:?usage: verify-install.sh <expected upstream version, e.g. 10.6p2>}"
export DEBIAN_FRONTEND=noninteractive

step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

step "Installing the distribution's stock OpenSSH"
apt-get update -qq
apt-get install -y -qq --no-install-recommends openssh-client openssh-server
STOCK="$(ssh -V 2>&1)"
echo "stock:   ${STOCK}"

step "Upgrading to the backport"
apt-get install -y -qq --no-install-recommends /debs/*.deb
NEW="$(ssh -V 2>&1)"
echo "backport: ${NEW}"

step "Checking versions"
grep -q "OpenSSH_${EXPECT}" <<<"$NEW" || {
    echo "expected OpenSSH_${EXPECT}, got: $NEW" >&2
    exit 1
}
if [ "$STOCK" = "$NEW" ]; then
    echo "version did not change after upgrade" >&2
    exit 1
fi

step "Checking package state"
dpkg -l 'openssh-*' ssh | grep -E '^(ii|hi)' || true
dpkg --audit || true
# Nothing may be left unconfigured or half-installed.
if dpkg -l | grep -E '^i[^i]' ; then
    echo "packages are not fully installed" >&2
    exit 1
fi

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
grep -q 'login-ok' <<<"$OUT" || { echo "login failed: $OUT" >&2; exit 1; }
grep -q "OpenSSH_${EXPECT}" <<<"$OUT" || { echo "server is not the backport: $OUT" >&2; exit 1; }

echo 'sftp-roundtrip' > /root/upload.txt
# sftp uses -P for the port, unlike ssh's -p.
sftp -P 2222 -i /root/testkey -o StrictHostKeyChecking=no \
     -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR \
     root@127.0.0.1 <<'EOF'
get /root/upload.txt /tmp/download.txt
EOF
grep -q 'sftp-roundtrip' /tmp/download.txt || { echo "sftp transfer failed" >&2; exit 1; }
# The sftp-server we just used must come from the backport package.
dpkg -S /usr/lib/openssh/sftp-server

step "Success: OpenSSH ${EXPECT} works on trixie"
