#!/usr/bin/env bash
# Builds OpenSTA (static timing and power analysis) and the CUDD library it
# needs, installing both under PREFIX (default ~/opensta). The setup-tools
# action runs this on Ubuntu 24.04 and caches the result.
# Needs: git cmake g++ make autoconf automake libtool tcl-dev swig bison flex
#        libeigen3-dev zlib1g-dev
set -euo pipefail

PREFIX=${1:-$HOME/opensta}
OPENSTA_COMMIT=${OPENSTA_COMMIT:?set OPENSTA_COMMIT}
CUDD_TAG=${CUDD_TAG:-cudd-3.0.0}
SRC=$(mktemp -d)
JOBS=$(nproc 2>/dev/null || sysctl -n hw.ncpu)

git clone --depth 1 --branch "$CUDD_TAG" https://github.com/ivmai/cudd.git "$SRC/cudd"
(cd "$SRC/cudd" && autoreconf -fi && ./configure --prefix="$PREFIX" && make -j"$JOBS" && make install)

git clone https://github.com/parallaxsw/OpenSTA.git "$SRC/opensta"
git -C "$SRC/opensta" checkout --quiet "$OPENSTA_COMMIT"
cmake -S "$SRC/opensta" -B "$SRC/opensta/build" -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCUDD_DIR="$PREFIX"
cmake --build "$SRC/opensta/build" -j"$JOBS"
cmake --install "$SRC/opensta/build"

rm -rf "$SRC"
"$PREFIX/bin/sta" -version
