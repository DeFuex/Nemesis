#!/usr/bin/env bash
set -e

export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
# shellcheck disable=SC1091
. "$NVM_DIR/nvm.sh"
nvm use 22

cd "$(dirname "$0")"

if [ -f .env ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ""|\#*) continue ;;
    esac
    key="${line%%=*}"
    value="${line#*=}"
    case "$key" in
      [A-Z0-9_]*)
        current="$(printenv "$key" || true)"
        if [ -z "$current" ]; then
          export "$key=$value"
        fi
        ;;
    esac
  done < .env
fi

if [ -n "${MESHY_API_KEY:-}" ]; then
  echo "MESHY_API_KEY: set"
else
  echo "MESHY_API_KEY: unset"
fi

if [ -n "${XAI_API_KEY:-}" ]; then
  echo "XAI_API_KEY: set"
else
  echo "XAI_API_KEY: unset"
fi

exec node src/server.js
