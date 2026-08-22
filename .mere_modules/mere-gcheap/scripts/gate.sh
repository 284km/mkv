#!/bin/sh
# The package's gate: every test runs on the interpreter AND the C backend and
# the outputs must match byte for byte; t1 additionally has its peak footprint
# asserted, because "final entries: 51" can be printed by a build that never
# compacted anything -- the number that proves the library works is the bound.
#
#   MERE=/path/to/mere ./scripts/gate.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
mere="${MERE:-mere}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# vendor the package into the sandbox the way a user would
mkdir -p "$tmp/.mere_modules"
ln -s "$root" "$tmp/.mere_modules/mere-gcheap"
cp "$root"/test/*.mere "$tmp/"

status=0
for t in "$tmp"/*.mere; do
  name="$(basename "$t" .mere)"
  i_out=$("$mere" "$t" 2>&1)
  "$mere" -c "$t" > "$tmp/$name.c" 2>&1 || { echo "FAIL $name (emit)"; status=1; continue; }
  clang -O2 "$tmp/$name.c" -o "$tmp/$name.bin" 2>/dev/null || { echo "FAIL $name (cc)"; status=1; continue; }
  c_out=$("$tmp/$name.bin" 2>&1)
  if [ "$i_out" = "$c_out" ]; then echo "PASS $name"; else
    echo "FAIL $name (interp and C disagree)"; status=1; fi
done

# the footprint bound: t1 churns ~10 MB onto a ~5 KB live set; anything over
# 8 MiB means the compactor is not compacting (its own first version peaked
# at 27 MiB and still printed the right answer).
peak=$(/usr/bin/time -l "$tmp/t1_gcloop_bounded.bin" 2>&1 >/dev/null | awk '/maximum resident|peak memory footprint/ {print int($1/1048576); exit}')
if [ "${peak:-999}" -le 8 ]; then echo "PASS footprint (${peak} MiB)"; else
  echo "FAIL footprint (${peak} MiB > 8)"; status=1; fi
exit $status
