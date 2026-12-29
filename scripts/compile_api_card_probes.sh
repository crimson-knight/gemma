#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
minecart install --frozen --skip-postinstall --skip-ai-docs --skip-ai-assistant

export CRYSTAL_WORKERS=1
export CRYSTAL_CACHE_DIR="$PWD/.crystal-cache/api-card-probes"

probe_count=0
error_count=0
warning_count=0

for probe_path in spec/api_card_probes/*.cr; do
  test -f "$probe_path" || continue
  probe_count=$((probe_count + 1))
  if output=$(crystal-alpha build --no-codegen --no-color "$probe_path" 2>&1); then
    warning_lines=$(printf '%s\n' "$output" | grep -Eic 'warning:' || true)
    warning_count=$((warning_count + warning_lines))
    if [ "$warning_lines" -gt 0 ]; then
      printf 'Warnings in %s:\n%s\n' "$(basename "$probe_path")" "$output"
    fi
  else
    error_count=$((error_count + 1))
    printf 'Compile error in %s:\n%s\n' "$(basename "$probe_path")" "$output"
  fi
done

if [ "$probe_count" -eq 0 ]; then
  printf 'Probe compile result: RED (0 probe files found)\n'
  exit 1
elif [ "$error_count" -gt 0 ]; then
  printf 'Probe compile result: RED (errors=%d, warnings=%d, probes=%d)\n' "$error_count" "$warning_count" "$probe_count"
  exit 1
elif [ "$warning_count" -gt 0 ]; then
  printf 'Probe compile result: YELLOW (errors=0, warnings=%d, probes=%d)\n' "$warning_count" "$probe_count"
  exit 1
else
  printf 'Probe compile result: GREEN (errors=0, warnings=0, probes=%d)\n' "$probe_count"
fi
