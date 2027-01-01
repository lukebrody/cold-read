load helper

# Writes $2 to the file named $1, then runs the hook as if Write had created it.
check_write() {
  printf '%s\n' "$2" > "$1"
  run "$ROOT/hooks/cold-read-comments.sh" <<< "$(jq --arg path "$PWD/$1" --arg content "$2" \
    '.tool_input.file_path = $path | .tool_input.content = $content' "$ROOT/test/fixtures/write.json")"
}

# Runs the hook as if Edit had replaced $2 with $3 in the file named $1, which must hold the result.
check_edit() {
  run "$ROOT/hooks/cold-read-comments.sh" <<< "$(jq --arg path "$PWD/$1" --arg old "$2" --arg new "$3" \
    '.tool_input.file_path = $path | .tool_input.old_string = $old | .tool_input.new_string = $new' "$ROOT/test/fixtures/edit.json")"
}

@test "stays silent when the checker replies OK" {
  check_write upload.py $'# Upload timeout in seconds\nTIMEOUT = 5'
  assert_silent
  assert_checker_saw '>>     1 # Upload timeout in seconds'
  assert_checker_saw '       2 TIMEOUT = 5'
}

@test "passes the checker's problems back to the agent" {
  export STUB_REPLY='1: "it" is unclear'
  check_write upload.py '# Retry it'
  [ "$status" -eq 0 ]
  jq -e '.hookSpecificOutput
    | .hookEventName == "PostToolUse"
      and (.additionalContext | contains("1: \"it\" is unclear"))' <<< "$output"
}

@test "marks only the comments an edit added" {
  printf '# Old comment\n# New comment\nx = 1\n' > a.py
  check_edit a.py $'# Old comment\nx = 1' $'# Old comment\n# New comment\nx = 1'
  assert_silent
  assert_checker_saw '       1 # Old comment'
  assert_checker_saw '>>     2 # New comment'
}

@test "ignores an edit that adds no comments" {
  printf '# Old comment\nx = 2\n' > a.py
  check_edit a.py $'# Old comment\nx = 1' $'# Old comment\nx = 2'
  assert_silent
  assert_not_checked
}

@test "shows separated comments as separate excerpts" {
  check_write a.py $'# First\nx = 1\ny = 2\n# Second'
  assert_silent
  [ "$(grep -c '^--- ' checker-stdin)" -eq 2 ]
}

@test "recognizes each comment style" {
  for line in '# hash' '// slashes' '/* block' ' * block body' '-- dashes' 'x = 1 # trailing' 'x = 1; // trailing'; do
    echo "line: $line"
    rm -f checker-stdin
    check_write source "$line"
    assert_silent
    assert_checker_saw ">>     1 $line"
  done
}

@test "ignores shebangs and linter directives" {
  check_write a.py $'#!/usr/bin/env python3\nimport os  # noqa\nx = 1  # type: ignore\n// eslint-disable-next-line\n// @ts-ignore'
  assert_silent
  assert_not_checked
}

@test "checks a file larger than Linux allows in one argument" {
  { echo '# Comment'; printf '%0200000d\n' 0; } > a.py
  jq --arg path "$PWD/a.py" --rawfile content a.py '.tool_input.file_path = $path | .tool_input.content = $content' \
    "$ROOT/test/fixtures/write.json" > payload.json
  run "$ROOT/hooks/cold-read-comments.sh" < payload.json
  assert_silent
  assert_checker_saw '>>     1 # Comment'
}

@test "ignores prose files" {
  for file in a.md a.markdown a.txt a.rst; do
    echo "file: $file"
    check_write "$file" '# Heading'
    assert_silent
    assert_not_checked
  done
}

@test "runs the checker without tools or user settings" {
  check_write a.py '# Comment'
  jq -Rse 'split("\n") as $args
    | def value($flag): $args[($args | index($flag)) + 1];
      value("--tools") == "" and value("--setting-sources") == ""' checker-args
}

@test "warns with the checker's output when it fails" {
  export STUB_STATUS=1 STUB_REPLY='Not logged in'
  check_write a.py '# Comment'
  assert_warned 'Not logged in'
}

@test "warns when the checker times out" {
  export STUB_SIGNAL=ALRM STUB_REPLY=
  check_write a.py '# Comment'
  assert_warned 'no answer after 110 seconds'
}
