#!/bin/sh
set -eu

# Use only the signed Noble archive from the last successful weekly build.
# Keep the same snapshot for index resolution, downloads and installation.
snapshot=20261130T030000Z
sources=/toolchain/ubuntu.list
lock_path=/toolchain/toolchain_packages.lock
test "$(dpkg --print-architecture)" = amd64
for suite in noble noble-updates noble-security; do
  printf 'deb [signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://snapshot.ubuntu.com/ubuntu/%s/ %s main universe\n' "$snapshot" "$suite"
done > "$sources"

snapshot_apt() {
  apt-get -o "Dir::Etc::sourcelist=$sources" -o Dir::Etc::sourceparts=- \
    -o Acquire::Retries=3 -o APT::Update::Error-Mode=any "$@"
}

snapshot_apt update -qq
set --
while read -r package version digest; do
  test -n "$digest"
  set -- "$@" "$package=$version"
done < "$lock_path"
test "$#" -gt 0
snapshot_apt install --download-only --no-install-recommends --yes "$@"
# Check every archive, including any extra dependency APT resolved.
for archive in /var/cache/apt/archives/*.deb; do
  package=$(dpkg-deb -f "$archive" Package)
  version=$(dpkg-deb -f "$archive" Version)
  expected=$(awk -v pkg="$package" -v ver="$version" '$1 == pkg && $2 == ver {print $3}' "$lock_path")
  test -n "$expected"
  printf '%s  %s\n' "$expected" "$archive" | sha256sum -c -
done
snapshot_apt install --no-download --no-install-recommends --yes "$@"

# The Dockerfile downloaded all three release archives and checked their SHA-256.
prefix=/opt/crystal-alpha
mkdir -p "$prefix"
tar -xzf /toolchain/crystal-alpha.tar.gz -C "$prefix"
test "$(cat "$prefix/SOURCE_COMMIT.txt")" = add764b787a6a1af0f31003e0e1c1cf263382b0e
tar -xzf /toolchain/minecart.tar.gz -C "$prefix/bin"
tar -xzf /toolchain/amber_cli.tar.gz -C "$prefix/bin" amber-lsp
rm /toolchain/crystal-alpha.tar.gz /toolchain/minecart.tar.gz /toolchain/amber_cli.tar.gz
ln -s crystal-alpha "$prefix/bin/crystal"
ln -s shards-alpha "$prefix/bin/shards"

mkdir -p /toolchain/receipts
check_version() {
  output=$("$1" --version)
  printf '%s\n' "$output" > "/toolchain/receipts/$1.txt"
  printf '%s\n' "$output"
  case "$output" in
    "$2 "*) ;;
    *) echo "$1: version mismatch" >&2; exit 1 ;;
  esac
}
check_version crystal-alpha 'Crystal 1.22.3'
check_version minecart 'Minecart 2025.11.25.15'
check_version shards-alpha 'Minecart 2025.11.25.15'
check_version amber-lsp 'amber-lsp 1.0.0 (amber_cli 2.0.33,'
sha256sum "$prefix/libexec/agent-crystal-bin" "$prefix/bin/minecart" "$prefix/bin/amber-lsp" > /toolchain/receipts/binaries.sha256
dpkg-query -W > /toolchain/receipts/system-packages.txt
