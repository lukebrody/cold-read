ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)

setup() {
  export PATH="$ROOT/test/stubs:$PATH"
  export CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/config"
  mkdir "$CLAUDE_CONFIG_DIR"
  export TMPDIR="$BATS_TEST_TMPDIR"
  unset COLD_READ_ACTIVE COLD_READ_BACKEND COLD_READ_MODEL
  cd "$BATS_TEST_TMPDIR"
}

assert_silent() {
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

assert_checked() {
  [ -f "$BATS_TEST_TMPDIR/checker-stdin" ]
}

assert_not_checked() {
  [ ! -e "$BATS_TEST_TMPDIR/checker-stdin" ]
}

assert_checker_saw() {
  grep -qF -- "$1" "$BATS_TEST_TMPDIR/checker-stdin"
}

assert_warned() {
  [ "$status" -eq 0 ]
  [ "$(jq -r .systemMessage <<< "$output")" = "cold-read check did not run: $1" ]
}
