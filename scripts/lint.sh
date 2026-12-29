#!/bin/sh
set -eu

# Incremental-12 packs Crystal::Location into a struct. Adapt only Ameba's
# extension in a temporary build tree, leaving the frozen install intact.
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
cp -R lib/ameba/src "$build/src"
location=src/ameba/ext/location.cr
sed -E 's/^class Crystal::Location$/struct Crystal::Location/; s/@(filename|line_number|column_number)/self.\1/g; s/self\.class\.new/Crystal::Location.new/g' \
  "lib/ameba/$location" > "$build/$location"
printf '%s  %s\n' 4ac9377683ab7e48fc5de51b6688191c14eedeacbb59455825458ac7e0a1865f "$build/$location" | sha256sum -c -

# Use the version from Ameba's lock entry and PCRE2 for its rule patterns.
version=$(awk '/^  ameba:$/ {getline; getline; print $2}' shard.lock)
test -n "$version"
mkdir -p bin
AMEBA_BUILD_VERSION="$version" crystal-alpha build -Duse_pcre2 "$build/src/cli.cr" -o bin/ameba
bin/ameba --version
bin/ameba src spec
