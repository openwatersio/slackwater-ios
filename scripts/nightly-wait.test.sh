#!/bin/bash
# Run nightly-wait.sh on Linux, where Nightly runs it. nightly.test.sh covers
# the whole release, including every timeout, but needs macOS.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/workspace/docs/release-notes"
echo 'Nightly notes' > "$TMP/workspace/docs/release-notes/1.2.0.md"

# Answers each `builds` call with the next line of $TMP/rows, repeating the last.
cat > "$TMP/bin/node" <<'EOF'
#!/bin/bash
set -euo pipefail
if [[ $2 == notes ]]; then
  echo "$3 $4" >> "$WAIT_STATE/notes"
  exit
fi
[[ "$1 $2" == 'scripts/asc.mjs builds' ]]
row=$(head -n 1 "$WAIT_STATE/rows")
if (( $(wc -l < "$WAIT_STATE/rows") > 1 )); then
  tail -n +2 "$WAIT_STATE/rows" > "$WAIT_STATE/rest"
  mv "$WAIT_STATE/rest" "$WAIT_STATE/rows"
fi
[[ $row != error ]] || exit 1
echo '11.2.0 (7)  VALID  2026-09-15T09:00:00Z  [Beta]'
[[ $row == unlisted ]] || echo "1.2.0 (${WAIT_BUILD:-7})  $row"
for build in 6 5 4 3 2; do echo "1.2.0 ($build)  VALID  2026-09-14T09:00:00Z  [Nightly]"; done
EOF
chmod +x "$TMP/bin/node"

fail() { echo "check failed: $1" >&2; exit 1; }
wait_for() {
  printf '%s\n' "$@" > "$TMP/rows"
  : > "$TMP/notes"
  WAIT_STATE=$TMP PATH="$TMP/bin:$PATH" NIGHTLY_POLL_SECONDS=0 \
    bash "$ROOT/scripts/nightly-wait.sh" "$TMP/workspace" 1.2.0 "${WAIT_BUILD:-7}" 2>&1
}
at=2026-09-15T09:00:00Z

wait_for unlisted error "PROCESSING  $at  []" "VALID  $at  []" "VALID  $at  [Nightly]" > /dev/null \
  || fail 'a build that finished processing was refused'
[[ $(< "$TMP/notes") == '7 docs/release-notes/1.2.0.md' ]] || fail 'notes were not attached exactly once'

output=$(wait_for "VALID  $at  [Nightly, Beta]") && fail 'a build in an external group passed'
[[ $output == *'wrong group'* && ! -s "$TMP/notes" ]] || fail "wrote notes on a build in Beta: $output"
output=$(wait_for "INVALID  $at  [Nightly]") && fail 'an invalid build passed'
[[ $output == *'failed processing'* ]] || fail "$output"
output=$(wait_for unlisted) && fail 'an unlisted build passed'
[[ $output == *'never listed'* ]] || fail "$output"

mv "$TMP/workspace/docs/release-notes/1.2.0.md" "$TMP/saved.md"
WAIT_BUILD=7.4.9 wait_for "VALID  $at  [Nightly]" >/dev/null
[[ $(< "$TMP/notes") == '7.4.9 /dev/null' ]] || fail 'comparison warning omitted without release notes'
wait_for "VALID  $at  [Nightly]" >/dev/null
[[ ! -s "$TMP/notes" ]] || fail 'ordinary build received comparison notes'
echo 'nightly wait checks passed'
