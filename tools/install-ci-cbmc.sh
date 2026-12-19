#!/bin/sh
# SPDX-License-Identifier: MIT
# Ubuntu 24.04 amd64 runners. Pin the upstream package and verify it before installation.
set -eu
file=ubuntu-24.04-cbmc-6.11.0-Linux.deb
cd "${RUNNER_TEMP:?}"
curl --fail --location --retry 3 --silent --show-error \
    "https://github.com/diffblue/cbmc/releases/download/cbmc-6.11.0/$file" -o "$file"
echo "b3721aa541038384d7801ea3aeabbcddc3e8845ac8f1cbff637cf8dec7481ac8  $file" | sha256sum -c -
sudo apt-get update
sudo apt-get install -y --no-install-recommends "./$file"
