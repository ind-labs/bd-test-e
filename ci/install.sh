#!/bin/sh
# Installs the Blood toolchain and the drip executable (checksums verified) and puts
# them on PATH for the following steps. Versions come from the workflow env.
set -eu
curl -fsSL -o blood.tgz "https://github.com/anomalyco/blood/releases/download/v$BLOOD_VERSION/blood-$BLOOD_VERSION-linux-x86_64.tar.gz"
echo "$BLOOD_SHA256  blood.tgz" | sha256sum -c
mkdir -p "$HOME/.local/blood" "$HOME/.local/bin"
tar -xzf blood.tgz -C "$HOME/.local/blood"
base="https://github.com/ind-labs/blood-drip-bin/releases/download/v$DRIP_VERSION"
curl -fsSL -O "$base/drip-$DRIP_VERSION-linux-x86_64"
curl -fsSL -O "$base/drip-$DRIP_VERSION-linux-x86_64.sha256"
sha256sum -c "drip-$DRIP_VERSION-linux-x86_64.sha256"
install -m 0755 "drip-$DRIP_VERSION-linux-x86_64" "$HOME/.local/bin/drip"
rm -f blood.tgz "drip-$DRIP_VERSION-linux-x86_64" "drip-$DRIP_VERSION-linux-x86_64.sha256"
echo "$HOME/.local/blood" >> "$GITHUB_PATH"
echo "$HOME/.local/bin" >> "$GITHUB_PATH"
