#!/usr/bin/env bash
# Builds the pinned upstream Berry interpreter into tools/berry_sim/.build/berry
# (gitignored). Needs git, make and a C compiler. Used locally and by CI.
set -euo pipefail
BERRY_TAG="v1.1.0"
BERRY_COMMIT="b5ede66721937533fbf5c286ef44a5111ea30c75"
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/.build"
if [ -x "$out/berry" ] && [ "$(cat "$out/COMMIT" 2>/dev/null)" = "$BERRY_COMMIT" ]; then
  echo "berry $BERRY_TAG already built: $out/berry"; exit 0
fi
rm -rf "$out/src"; mkdir -p "$out"
git clone --quiet --depth 1 --branch "$BERRY_TAG" https://github.com/berry-lang/berry "$out/src"
got="$(git -C "$out/src" rev-parse HEAD)"
if [ "$got" != "$BERRY_COMMIT" ]; then
  echo "ERROR: berry $BERRY_TAG is $got, expected $BERRY_COMMIT" >&2; exit 1
fi
# The simulator never uses the interactive REPL: build without GNU readline
# so CI runners and laptops don't need libreadline-dev.
sed -i.bak -e '/-DUSE_READLINE_LIB/d' -e 's/-lreadline //' "$out/src/Makefile"
make -C "$out/src" -j"$(nproc 2>/dev/null || echo 2)" >/dev/null
cp "$out/src/berry" "$out/berry"
echo "$BERRY_COMMIT" > "$out/COMMIT"
echo "built $out/berry ($BERRY_TAG)"
