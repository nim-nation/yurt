#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
nimony=${NIMONY:-nimony}
cd "$root"
for e in examples/*.nim; do
  echo "== $e"
  "$nimony" c -r "$e"
done