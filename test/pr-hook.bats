load helper

check_command() {
  run "$ROOT/hooks/cold-read-check.sh" <<< "$(jq --arg command "$1" --arg cwd "$PWD" '.tool_input.command = $command | .cwd = $cwd' "$ROOT/test/fixtures/bash.json")"
}

assert_denied() {
  [ "$status" -eq 0 ]
  jq -e --arg text "$1" '.hookSpecificOutput
    | .hookEventName == "PreToolUse"
      and .permissionDecision == "deny"
      and (.permissionDecisionReason | contains($text))' <<< "$output"
}

@test "allows a captured gh pr create when the checker replies OK" {
  run "$ROOT/hooks/cold-read-check.sh" < "$ROOT/test/fixtures/bash.json"
  assert_silent
  assert_checker_saw 'gh pr create --title "Retry failed uploads up to three times"'
}

@test "denies with the checker's problems" {
  export STUB_REPLY='"the thing": unclear'
  check_command 'gh pr create -t "Fix the thing" -b "Uploads retry."'
  assert_denied '"the thing": unclear'
}

@test "checks every command that writes a title or description" {
  for command in 'gh pr create' 'gh pr new' 'gh pr edit 1' 'glab mr create' 'glab mr new' 'glab mr update 1' 'cd sub && gh pr create'; do
    echo "command: $command"
    rm -f checker-stdin
    check_command "$command -t Title"
    assert_silent
    assert_checked
  done
}

@test "ignores other commands" {
  for command in 'ls' 'gh pr view 1' 'gh issue create -t Title' 'glab mr list'; do
    echo "command: $command"
    check_command "$command"
    assert_silent
    assert_not_checked
  done
}

@test "COLD_READ_OK skips the check" {
  check_command 'COLD_READ_OK=1 gh pr create -t Title -b "This fixes it."'
  assert_silent
  assert_not_checked
}

@test "denies a body that opens with a pronoun without calling the checker" {
  check_command 'gh pr create -t Title -b "This fixes uploads."'
  assert_denied 'This fixes uploads.'
  assert_not_checked
}

@test "denies a later heredoc paragraph that opens with a pronoun" {
  check_command "gh pr create -t Title -F - <<'EOF'
Uploads retry three times.

Both limits are configurable.
EOF"
  assert_denied 'Both limits are configurable.'
  assert_not_checked
}

@test "allows a pronoun that starts a wrapped line within a paragraph" {
  check_command "gh pr create -t Title -F - <<'EOF'
Uploads retry three times.
This limit is configurable.
EOF"
  assert_silent
  assert_checked
}

@test "sends the contents of a body file" {
  echo 'Uploads retry three times.' > body.md
  for flag in '--body-file body.md' '--body-file=body.md' '-F body.md' "-F '$PWD/body.md'"; do
    echo "flag: $flag"
    rm -f checker-stdin
    check_command "gh pr create -t Title $flag"
    assert_silent
    assert_checker_saw 'Uploads retry three times.'
  done
}

@test "still checks the command when the body file is missing" {
  check_command 'gh pr create -t Title -F missing.md'
  assert_silent
  assert_checker_saw 'gh pr create -t Title -F missing.md'
}

@test "ignores a body file that exists only in the hook's own directory" {
  echo 'Unrelated text.' > body.md
  mkdir project
  run "$ROOT/hooks/cold-read-check.sh" <<< "$(jq --arg cwd "$PWD/project" \
    '.tool_input.command = "gh pr create -t Title -F body.md" | .cwd = $cwd' "$ROOT/test/fixtures/bash.json")"
  assert_silent
  assert_checked
  ! grep -qF 'Unrelated text.' checker-stdin
}

@test "accepts an OK followed by extra text" {
  export STUB_REPLY=$'OK\n\nSummary: no problems.'
  check_command 'gh pr create -t Title'
  assert_silent
}

@test "denies a reply that only starts with OK" {
  export STUB_REPLY='OK overall, but "it" is unclear'
  check_command 'gh pr create -t Title'
  assert_denied '"it" is unclear'
}

@test "runs the checker without tools or user settings" {
  check_command 'gh pr create -t Title'
  jq -Rse 'split("\n") as $args
    | def value($flag): $args[($args | index($flag)) + 1];
      value("--tools") == "" and value("--setting-sources") == ""' checker-args
}

@test "passes only apiKeyHelper from the user's settings" {
  echo '{"apiKeyHelper": "get-key", "hooks": {}}' > "$CLAUDE_CONFIG_DIR/settings.json"
  check_command 'gh pr create -t Title'
  grep -qxF '{"apiKeyHelper":"get-key"}' checker-args
}

@test "warns with the checker's output when it fails" {
  export STUB_STATUS=1 STUB_REPLY='Not logged in'
  check_command 'gh pr create -t Title'
  assert_warned 'Not logged in'
}

@test "warns with the exit status when the checker fails silently" {
  export STUB_STATUS=3 STUB_REPLY=
  check_command 'gh pr create -t Title'
  assert_warned 'claude exited with status 3'
}

@test "warns when the checker times out" {
  export STUB_SIGNAL=ALRM STUB_REPLY=
  check_command 'gh pr create -t Title'
  assert_warned 'no answer after 110 seconds'
}
