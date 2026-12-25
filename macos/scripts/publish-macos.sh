#!/bin/bash
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd -P)"
exec /usr/bin/python3 "$scripts/publish-macos.py" "$@"
