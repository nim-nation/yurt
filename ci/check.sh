#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

# yurt is a front-end over lattice. It must not know TOML or the web stack.
if grep -RnE '^[[:space:]]*(import|from)[[:space:]].*(tome|jot|stratus|siphon|vessel|helm|anchor|breeze|pulse)\\b' src; then
  echo "yurt: layering violation" >&2
  exit 1
fi

# Tests live in run-tests.sh, a separate CI job (test stage).

"$root/examples/run-all.sh"
