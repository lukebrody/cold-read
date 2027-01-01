load helper

check_command() {
  run "$ROOT/hooks/cold-read-check.sh" <<< "$(jq --arg command "$1" --arg cwd "$PWD" \
    '.tool_input.command = $command | .cwd = $cwd' "$ROOT/test/fixtures/codex-bash.json")"
}

# Runs the hook as if apply_patch had applied $1. The patched files must already hold the result.
check_patch() {
  run "$ROOT/hooks/cold-read-comments.sh" <<< "$(jq --arg patch "$1" --arg cwd "$PWD" \
    '.tool_input.command = $patch | .cwd = $cwd' "$ROOT/test/fixtures/codex-apply-patch.json")"
}

assert_denied() {
  [ "$status" -eq 0 ]
  jq -e --arg text "$1" '.hookSpecificOutput
    | .hookEventName == "PreToolUse"
      and .permissionDecision == "deny"
      and (.permissionDecisionReason | contains($text))' <<< "$output"
}

@test "codex: allows a captured gh pr create when the checker replies OK" {
  run "$ROOT/hooks/cold-read-check.sh" < "$ROOT/test/fixtures/codex-bash.json"
  assert_silent
  assert_checker_saw 'gh pr create --title "Retry failed uploads up to three times"'
}

@test "codex: denies with the checker's problems" {
  export STUB_REPLY='"the thing": unclear'
  check_command 'gh pr create -t "Fix the thing" -b "Uploads retry."'
  assert_denied '"the thing": unclear'
}

@test "codex: denies a body that opens with a pronoun without calling the checker" {
  check_command 'gh pr create -t Title -b "This fixes uploads."'
  assert_denied 'This fixes uploads.'
  assert_not_checked
}

@test "codex: ignores other commands" {
  check_command 'gh pr view 1'
  assert_silent
  assert_not_checked
}

@test "codex: COLD_READ_OK skips the check" {
  check_command 'COLD_READ_OK=1 gh pr create -t Title -b "This fixes it."'
  assert_silent
  assert_not_checked
}

@test "codex: COLD_READ_ACTIVE skips the check" {
  export COLD_READ_ACTIVE=1
  check_command 'gh pr create -t Title'
  assert_silent
  assert_not_checked
}

@test "codex: sends the contents of a body file" {
  echo 'Uploads retry three times.' > body.md
  check_command 'gh pr create -t Title -F body.md'
  assert_silent
  assert_checker_saw 'Uploads retry three times.'
}

@test "codex: checks the comments in an added file" {
  printf '# Upload timeout in seconds\nTIMEOUT = 5\n' > b.py
  check_patch "$(jq -r .tool_input.command "$ROOT/test/fixtures/codex-apply-patch.json")"
  assert_silent
  assert_checker_saw '>>     1 # Upload timeout in seconds'
  assert_checker_saw '       2 TIMEOUT = 5'
}

@test "codex: passes the checker's problems back to the agent" {
  export STUB_REPLY='1: "it" is unclear'
  echo '# Retry it' > a.py
  check_patch $'*** Begin Patch\n*** Add File: a.py\n+# Retry it\n*** End Patch'
  [ "$status" -eq 0 ]
  jq -e '.hookSpecificOutput
    | .hookEventName == "PostToolUse"
      and (.additionalContext | contains("1: \"it\" is unclear"))' <<< "$output"
}

@test "codex: marks only the comments a patch added, in every file" {
  printf '# Old comment\n# New comment\nx = 1\n' > a.py
  printf '# Moved comment\n' > c.py
  echo '# Heading' > d.md
  check_patch $'*** Begin Patch\n*** Update File: a.py\n@@\n-# Old comment\n+# Old comment\n+# New comment\n x = 1\n*** Update File: b.py\n*** Move to: c.py\n@@\n+# Moved comment\n*** Delete File: gone.py\n*** Add File: d.md\n+# Heading\n*** End Patch'
  assert_silent
  assert_checker_saw '       1 # Old comment'
  assert_checker_saw '>>     2 # New comment'
  assert_checker_saw '>>     1 # Moved comment'
  [ "$(grep -c '^--- ' checker-stdin)" -eq 2 ]
}

@test "codex: ignores a patch that adds no comments" {
  printf '# Old comment\nx = 2\n' > a.py
  check_patch $'*** Begin Patch\n*** Update File: a.py\n@@\n # Old comment\n-x = 1\n+x = 2\n*** End Patch'
  assert_silent
  assert_not_checked
}

@test "codex: ignores a patch that failed" {
  echo '# Comment' > a.py
  run "$ROOT/hooks/cold-read-comments.sh" <<< "$(jq --arg cwd "$PWD" \
    '.tool_input.command = "*** Begin Patch\n*** Add File: a.py\n+# Comment\n*** End Patch" | .cwd = $cwd | .tool_response = "Exit code: 1\nOutput:\n"' \
    "$ROOT/test/fixtures/codex-apply-patch.json")"
  assert_silent
  assert_not_checked
}

@test "codex: runs the checker without tools or MCP servers" {
  export STUB_MCP_SERVERS='[{"name": "github"}, {"name": "dotted.name"}]'
  check_command 'gh pr create -t Title'
  assert_silent
  for feature in hooks shell_tool plugins apps; do
    echo "feature: $feature"
    grep -A1 -xF -- --disable checker-args | grep -qxF "$feature"
  done
  grep -qxF 'mcp_servers={"github"={enabled=false},"dotted.name"={enabled=false}}' checker-args
  grep -A1 -xF -- -s checker-args | grep -qxF read-only
}

@test "codex: sends the instructions separately from the text under review" {
  check_command 'gh pr create -t Title'
  grep -q '^developer_instructions="You check the wording' checker-args
  ! grep -qF 'You check the wording' checker-stdin
}

@test "codex: COLD_READ_MODEL sets the model" {
  export COLD_READ_MODEL=gpt-test
  check_command 'gh pr create -t Title'
  grep -A1 -xF -- -m checker-args | grep -qxF gpt-test
}

@test "codex: warns with the error the checker wrote to stderr" {
  export STUB_STATUS=1 STUB_REPLY= STUB_STDERR=$'workdir: /tmp\nError: Not logged in.\n'
  check_command 'gh pr create -t Title'
  assert_warned 'Error: Not logged in.'
}

@test "codex: warns with the exit status when the checker fails silently" {
  export STUB_STATUS=3 STUB_REPLY=
  check_command 'gh pr create -t Title'
  assert_warned 'codex exited with status 3'
}

@test "codex: warns instead of checking when the MCP servers cannot be listed" {
  export STUB_MCP_SERVERS= STUB_MCP_STATUS=1 STUB_MCP_STDERR='Error: bad config'
  check_command 'gh pr create -t Title'
  assert_warned 'Error: bad config'
  assert_not_checked
}

@test "codex: warns when the checker times out" {
  export STUB_SIGNAL=ALRM STUB_REPLY=
  check_command 'gh pr create -t Title'
  assert_warned 'no answer after 110 seconds'
}
