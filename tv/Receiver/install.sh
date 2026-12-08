#!/bin/bash
# Run after setup.sh. Keep the pairing material off stdout and out of Git.
set -euo pipefail
cd "$(dirname "$0")/.."
host=${1:?Specify the SSH host running Docker}
ssh "$host" 'set -e
  umask 077
  mkdir -p ~/.config/systemd/user ~/.local/share/churn
  test ! -e ~/.local/share/churn/token || test -e ~/.local/share/churn/receiver.py
  docker pull mikebrady/shairport-sync:5.6.3-classic'
COPYFILE_DISABLE=1 tar -cf - -C "$PWD/Receiver" receiver.py churn.service \
    -C "$PWD/.build/private" server.key server.pem token network |
  ssh "$host" 'set -e
    umask 077
    cd ~/.local/share/churn
    tar -xf -
    cp churn.service ~/.config/systemd/user/churn.service
    systemctl --user daemon-reload
    systemctl --user enable churn.service
    systemctl --user restart churn.service
    systemctl --user is-active churn.service'
