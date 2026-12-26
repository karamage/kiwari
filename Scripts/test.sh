#!/bin/sh
# Runs the tests. With only the Command Line Tools installed, Swift Testing has to be
# pointed at its framework by hand; with Xcode this is plain `swift test`.
set -e
cd "$(dirname "$0")/.."
DEV="$(xcode-select -p)"
if [ "$DEV" = "/Library/Developer/CommandLineTools" ]; then
  F="$DEV/Library/Developer"
  exec swift test --scratch-path .build/tests -Xswiftc "-F$F/Frameworks" -Xlinker "-F$F/Frameworks" -Xlinker -rpath -Xlinker "$F/Frameworks" -Xlinker -rpath -Xlinker "$F/usr/lib" "$@"
fi
exec swift test "$@"
