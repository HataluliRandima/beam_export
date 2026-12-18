#!/usr/bin/env bash
# Compiles BeamExport as a dependency of a throwaway project, once per combination
# of optional dependencies, and fails if any compile prints a warning. Users see
# warnings from dependencies, and this repo's own test environment always has
# every optional dependency installed, so it cannot catch them.
#
# Usage: .github/scripts/check-optional-deps.sh
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

combos=(
  ''
  '{:decimal, "~> 2.0 or ~> 3.0"}'
  '{:plug, "~> 1.14"}'
  '{:exceed, "~> 0.7"}'
  '{:ecto, "~> 3.10"}'
  '{:ecto_sql, "~> 3.10"}, {:plug, "~> 1.14"}, {:exceed, "~> 0.7"}'
)

failed=0

for combo in "${combos[@]}"; do
  extra=""
  [ -n "$combo" ] && extra=", $combo"
  dir="$work/app"
  rm -rf "$dir"
  mkdir -p "$dir/lib"

  cat > "$dir/mix.exs" <<MIX
defmodule CheckOptionalDeps.MixProject do
  use Mix.Project

  def project do
    [
      app: :check_optional_deps,
      version: "0.1.0",
      elixir: "~> 1.17",
      deps: [{:beam_export, path: "$repo"}$extra]
    ]
  end
end
MIX

  (cd "$dir" && mix deps.get > /dev/null)
  output="$(cd "$dir" && mix compile 2>&1)"

  if grep -q "warning:" <<< "$output"; then
    echo "FAIL  optional deps: ${combo:-none}"
    grep -A8 "warning:" <<< "$output"
    failed=1
  else
    echo "ok    optional deps: ${combo:-none}"
  fi
done

exit "$failed"
