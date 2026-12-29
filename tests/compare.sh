#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
node tests/cli.mjs
node tests/oracle.mjs
