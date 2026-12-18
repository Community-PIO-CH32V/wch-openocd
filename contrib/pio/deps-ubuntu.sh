#!/bin/sh
# Build dependencies for the linux-x64 and windows-x86 package builds (Ubuntu 20.04,
# chosen for its old glibc 2.31 so the Linux binary runs on older distributions).
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends build-essential autoconf automake libtool \
  pkg-config texinfo git curl ca-certificates bzip2 file libudev-dev \
  gcc-mingw-w64-i686 g++-mingw-w64-i686 binutils-mingw-w64-i686
