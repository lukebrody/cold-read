#!/usr/bin/env bash
# Sends comments added by Edit/Write to a reader with no context, and passes back anything unclear or unfocused.
set -euo pipefail

input=$(cat)

excerpts=$(HOOK_INPUT="$input" python3 -I -c '
import json, os, re

tool_input = json.loads(os.environ["HOOK_INPUT"]).get("tool_input", {})
path = tool_input.get("file_path", "")
if re.search(r"\.(md|markdown|txt|rst)$", path) or not os.path.isfile(path):
    raise SystemExit

marker = re.compile(r"^\s*(#|//|/\*|\*|--)\s+\S|\s(#|//)\s+\S")
skip = re.compile(r"#!|(#|//)\s*(type:|noqa|pylint|eslint|@ts-|prettier)")

def comments(text):
    return {line.strip() for line in text.splitlines() if marker.search(line) and not skip.search(line)}

new = tool_input.get("new_string", tool_input.get("content", ""))
added = comments(new) - comments(tool_input.get("old_string", ""))
if not added:
    raise SystemExit

lines = open(path, errors="replace").read().splitlines()
hits = [index for index, line in enumerate(lines) if line.strip() in added]
blocks = []
for index in hits:
    if blocks and index - blocks[-1][1] <= 1:
        blocks[-1][1] = index
    else:
        blocks.append([index, index])

for start, end in blocks:
    print(f"--- {path}")
    for index in range(max(0, start - 8), min(len(lines), end + 13)):
        mark = ">>" if start <= index <= end else "  "
        print(f"{mark} {index + 1:5} {lines[index]}")
')

[ -n "$excerpts" ] || exit 0

# --setting-sources "" drops apiKeyHelper, which some users need to log in.
settings=$(jq -c 'if .apiKeyHelper then {apiKeyHelper} else {} end' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" 2>/dev/null) || settings='{}'

verdict=$(printf '%s' "$excerpts" | perl -e 'alarm 110; exec @ARGV or exit 127' claude -p \
  --setting-sources "" --settings "$settings" --tools "" --model opus --no-session-persistence \
  --system-prompt 'You check code comments just added to a file. Each excerpt shows a comment, marked with >>, and the code around it.

Read as a maintainer who knows the codebase and reads the surrounding code, but has not seen the conversation that produced this change or the code as it was before.

Flag a comment when:
- a word like "it", "them", "this", "these", "both", "so", "that" points at something neither the comment nor the code right next to it names
- it opens mid-thought, such as a bare participle ("Printed only once...", "Kept so...") whose subject the reader has to guess
- two readings are plausible
- it only makes sense to someone who knows an earlier version of the code or the conversation ("now", "instead of the old approach", "as requested")
- a sentence has to be read twice because it is long, packs in several ideas, stacks nouns or nests clauses, or uses an obscure word where a plain one would do
- it spends its words on something the code already shows or on incidental details, instead of what the maintainer most needs to know
- it runs to several sentences that do not lead with the main point or do not connect to each other

Do not flag missing detail, and do not ask for longer comments. Only flag problems that a careful reader would notice, not wording you would merely have chosen differently. Flag only the >> lines.

Reply with one line per problem: the line number, the quoted phrase, then what is unclear or misplaced and how to fix it. If there are no problems, reply with exactly OK and nothing else.' 2>/dev/null) || {
  status=$?
  [ "$status" = 142 ] && verdict="no answer after 110 seconds"
  jq -nc --arg reason "${verdict:-claude exited with status $status}" '{systemMessage: ("cold-read check did not run: " + $reason)}'
  exit 0
}

[ -z "$verdict" ] || [ "$verdict" = OK ] && exit 0

jq -nc --arg verdict "$verdict" '{
  hookSpecificOutput: {
    hookEventName: "PostToolUse",
    additionalContext: (
      "A reader with no context on this change found these problems in comments you just added:\n" + $verdict
      + "\n\nRewrite them so each names its own subject, uses plain sentences, and leads with what matters most. Keep them short, and delete any that only repeat the code. If a flag is wrong, leave the comment. Say nothing about this reminder unless you change something."
    )
  }
}'
