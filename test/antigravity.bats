load helper

check_command() {
  run "$ROOT/hooks/cold-read-check.sh" <<< "$(jq --arg command "$1" --arg cwd "$PWD" \
    '.toolCall.args.CommandLine = $command | .cwd = $cwd' "$ROOT/test/fixtures/antigravity-run-command.json")"
}

# Runs the PR hook again as if the command had printed "Created.".
finish_command() {
  run "$ROOT/hooks/cold-read-check.sh" <<< "$(jq '.hookEventName = "PostToolUse" | .result = "Created." | .error = ""' \
    "$ROOT/test/fixtures/antigravity-run-command.json")"
}

# Writes $2 to the file named $1, then runs the hook as if write_file had created it.
check_write() {
  printf '%s\n' "$2" > "$1"
  run "$ROOT/hooks/cold-read-comments.sh" <<< "$(jq --arg path "$PWD/$1" --arg content "$2" \
    '.toolCall.args.Path = $path | .toolCall.args.Content = $content' "$ROOT/test/fixtures/antigravity-write-file.json")"
}

# Runs the hook as if edit_file had been called with the arguments $1. The file must already hold the result.
check_edit() {
  run "$ROOT/hooks/cold-read-comments.sh" <<< "$(jq --argjson args "$1" --arg cwd "$PWD" \
    '.toolCall.args = $args | .cwd = $cwd' "$ROOT/test/fixtures/antigravity-edit-file.json")"
}

assert_noop() {
  [ "$status" -eq 0 ]
  [ "$output" = '{}' ]
}

assert_denied() {
  [ "$status" -eq 0 ]
  jq -e --arg text "$1" '.decision == "deny" and (.reason | contains($text))' <<< "$output"
}

assert_result() {
  [ "$status" -eq 0 ]
  [ "$(jq -r .overwriteResult <<< "$output")" = "$1" ]
}

@test "antigravity: allows a captured gh pr create when the checker replies OK" {
  run "$ROOT/hooks/cold-read-check.sh" < "$ROOT/test/fixtures/antigravity-run-command.json"
  assert_noop
  assert_checker_saw 'gh pr create --title "Retry failed uploads up to three times"'
  finish_command
  assert_noop
}

@test "antigravity: denies with the checker's problems" {
  export STUB_REPLY='"the thing": unclear'
  check_command 'gh pr create -t "Fix the thing" -b "Uploads retry."'
  assert_denied '"the thing": unclear'
}

@test "antigravity: denies a body that opens with a pronoun without calling the checker" {
  check_command 'gh pr create -t Title -b "This fixes uploads."'
  assert_denied 'This fixes uploads.'
  assert_not_checked
}

@test "antigravity: ignores other commands" {
  check_command 'gh pr view 1'
  assert_noop
  assert_not_checked
}

@test "antigravity: COLD_READ_OK skips the check" {
  check_command 'COLD_READ_OK=1 gh pr create -t Title -b "This fixes it."'
  assert_noop
  assert_not_checked
}

@test "antigravity: COLD_READ_ACTIVE skips the check" {
  export COLD_READ_ACTIVE=1
  check_command 'gh pr create -t Title'
  assert_noop
  assert_not_checked
}

@test "antigravity: sends the contents of a body file" {
  echo 'Uploads retry three times.' > body.md
  check_command 'gh pr create -t Title -F body.md'
  assert_noop
  assert_checker_saw 'Uploads retry three times.'
}

@test "antigravity: checks the comments in a written file" {
  check_write upload.py $'# Upload timeout in seconds\nTIMEOUT = 5'
  assert_noop
  assert_checker_saw '>>     1 # Upload timeout in seconds'
  assert_checker_saw '       2 TIMEOUT = 5'
}

@test "antigravity: adds the checker's problems to the tool result" {
  export STUB_REPLY='1: "it" is unclear'
  check_write upload.py '# Retry it'
  [ "$status" -eq 0 ]
  jq -e '.overwriteResult | startswith("Created file.\n\n") and contains("1: \"it\" is unclear")' <<< "$output"
}

@test "antigravity: marks only the comments an edit added" {
  printf '# Old comment\n# New comment\nx = 1\n' > a.py
  check_edit '{"Path": "a.py", "Target": "# Old comment\nx = 1", "Replacement": "# Old comment\n# New comment\nx = 1"}'
  assert_noop
  assert_checker_saw '       1 # Old comment'
  assert_checker_saw '>>     2 # New comment'
}

@test "antigravity: checks every edit in a multi-part edit" {
  printf '# First\nx = 1\ny = 2\n# Second\n' > a.py
  check_edit '{"Path": "a.py", "Edits": [{"Target": "x = 1", "Replacement": "# First\nx = 1"}, {"Target": "y = 2", "Replacement": "y = 2\n# Second"}]}'
  assert_noop
  [ "$(grep -c '^--- ' checker-stdin)" -eq 2 ]
}

@test "antigravity: ignores an edit that adds no comments" {
  printf '# Old comment\nx = 2\n' > a.py
  check_edit '{"Path": "a.py", "Target": "# Old comment\nx = 1", "Replacement": "# Old comment\nx = 2"}'
  assert_noop
  assert_not_checked
}

@test "antigravity: ignores prose files" {
  check_write a.md '# Heading'
  assert_noop
  assert_not_checked
}

@test "antigravity: runs the checker as an agent without tools" {
  check_command 'gh pr create -t Title'
  grep -A1 -xF -- --agent checker-args | grep -qxF cold-read
  grep -qxF 'tools: []' checker-agent
  grep -qxF 'excludeDefaultComponents: true' checker-agent
  grep -q '^You check the wording' checker-agent
  grep -A1 -xF -- --settings checker-args | tail -1 | jq -e '.permissions.deny
    | contains(["command(*)", "read_file(*)", "write_file(*)", "read_url(*)", "execute_url(*)", "download_url(*)", "mcp(*)"])'
}

@test "antigravity: sends the text under review on stdin" {
  printf '%0200000d' 0 > body.md
  check_command 'gh pr create -t Title -F body.md'
  assert_noop
  [ "$(wc -c < checker-stdin)" -gt 200000 ]
  [ "$(wc -c < checker-args)" -lt 1000 ]
}

@test "antigravity: COLD_READ_MODEL sets the model" {
  export COLD_READ_MODEL=gemini-test
  check_command 'gh pr create -t Title'
  grep -A1 -xF -- --model checker-args | grep -qxF gemini-test
}

@test "antigravity: adds a PR check failure to the command's result once" {
  export STUB_STATUS=1 STUB_REPLY= STUB_STDERR=$'error: invalid model selection\nAvailable models:\n  Gemini\n'
  check_command 'gh pr create -t Title'
  assert_noop
  finish_command
  assert_result $'Created.\n\ncold-read check did not run: error: invalid model selection'
  finish_command
  assert_noop
}

@test "antigravity: adds a comment check failure to the edit's result" {
  export STUB_STATUS=3 STUB_REPLY=
  check_write a.py '# Comment'
  assert_result $'Created file.\n\ncold-read check did not run: agy exited with status 3'
}

@test "antigravity: warns when the checker times out" {
  export STUB_SIGNAL=ALRM STUB_REPLY=
  check_write a.py '# Comment'
  assert_result $'Created file.\n\ncold-read check did not run: no answer after 110 seconds'
}
