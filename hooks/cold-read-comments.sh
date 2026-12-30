#!/usr/bin/env bash
# Sends newly added code comments to a reader with no context, and passes back anything unclear or unfocused.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=hooks/cold-read-run.sh
source "$SCRIPT_DIR/cold-read-run.sh"

input=$(cat)
host=$(cold_read_detect_host "$input")

[ "${COLD_READ_ACTIVE:-}" = "1" ] && cold_read_noop "$host"

excerpts=$(HOOK_INPUT="$input" python3 -I -c '
import json, os, re

data = json.loads(os.environ["HOOK_INPUT"])
cwd = data.get("cwd", "")

marker = re.compile(r"^\s*(#|//|/\*|\*|--)\s+\S|\s(#|//)\s+\S")
skip = re.compile(r"#!|(#|//)\s*(type:|noqa|pylint|eslint|@ts-|prettier)")

def comments(text):
    return {line.strip() for line in text.splitlines() if marker.search(line) and not skip.search(line)}

def resolve_path(path):
    if path and not os.path.isabs(path) and cwd:
        candidate = os.path.join(cwd, path)
        if os.path.isfile(candidate):
            return candidate
    return path

def parse_apply_patch(patch_text):
    entries = []
    cur_path = None
    new_lines = []
    old_lines = []
    deleting = False

    def flush():
        if cur_path and not deleting:
            entries.append((cur_path, "\n".join(new_lines), "\n".join(old_lines)))

    for line in patch_text.splitlines():
        if line.startswith("*** Begin Patch") or line.startswith("*** End Patch"):
            if line.startswith("*** End Patch"):
                flush()
                cur_path = None
            continue
        if line.startswith("*** Add File: "):
            flush()
            cur_path = line[len("*** Add File: "):].strip()
            new_lines, old_lines, deleting = [], [], False
            continue
        if line.startswith("*** Update File: "):
            flush()
            cur_path = line[len("*** Update File: "):].strip()
            new_lines, old_lines, deleting = [], [], False
            continue
        if line.startswith("*** Delete File: "):
            flush()
            cur_path = None
            new_lines, old_lines, deleting = [], [], True
            continue
        if line.startswith("*** Move to: "):
            cur_path = line[len("*** Move to: "):].strip()
            continue
        if line.startswith("@@") or line.startswith("*** "):
            continue
        if cur_path and not deleting:
            if line.startswith("+"):
                new_lines.append(line[1:])
            elif line.startswith("-"):
                old_lines.append(line[1:])
    flush()
    return entries

entries = []

if "toolCall" in data:
    # Antigravity PostToolUse payload
    if data.get("error"):
        raise SystemExit
    tool_call = data.get("toolCall", {})
    tool_name = tool_call.get("name", "")
    args = tool_call.get("args", {})
    if tool_name == "write_file":
        entries.append((args.get("Path", ""), args.get("Content", ""), ""))
    elif tool_name == "edit_file":
        path = args.get("Path", "")
        if "Edits" in args and isinstance(args["Edits"], list):
            new = "\n".join(e.get("Replacement", "") for e in args["Edits"] if isinstance(e, dict))
            old = "\n".join(e.get("Target", "") for e in args["Edits"] if isinstance(e, dict))
            entries.append((path, new, old))
        else:
            entries.append((path, args.get("Replacement", ""), args.get("Target", "")))
    elif tool_name == "write_to_file":
        entries.append((args.get("TargetFile", ""), args.get("CodeContent", ""), ""))
    elif tool_name == "replace_file_content":
        entries.append((args.get("TargetFile", ""), args.get("ReplacementContent", ""), args.get("TargetContent", "")))
    elif tool_name == "multi_replace_file_content":
        path = args.get("TargetFile", "")
        chunks = args.get("ReplacementChunks", [])
        if isinstance(chunks, list):
            new = "\n".join(c.get("ReplacementContent", "") for c in chunks if isinstance(c, dict))
            old = "\n".join(c.get("TargetContent", "") for c in chunks if isinstance(c, dict))
            entries.append((path, new, old))
else:
    # Claude Code or Codex PostToolUse payload
    tool_name = data.get("tool_name", "")
    tool_input = data.get("tool_input", {})
    tool_response = data.get("tool_response", "")
    if isinstance(tool_response, str) and re.search(r"^Exit code:\s*(?!0\b)\d+", tool_response, re.M):
        raise SystemExit
    if tool_name == "apply_patch":
        entries.extend(parse_apply_patch(tool_input.get("command", "")))
    else:
        path = tool_input.get("file_path", "")
        new = tool_input.get("new_string", tool_input.get("content", ""))
        old = tool_input.get("old_string", "")
        entries.append((path, new, old))

for display_path, new_text, old_text in entries:
    path = resolve_path(display_path)
    if not path or re.search(r"\.(md|markdown|txt|rst)$", path, re.I) or not os.path.isfile(path):
        continue
    added = comments(new_text) - comments(old_text)
    if not added:
        continue

    lines = open(path, errors="replace").read().splitlines()
    hits = [index for index, line in enumerate(lines) if line.strip() in added]
    blocks = []
    for index in hits:
        if blocks and index - blocks[-1][1] <= 1:
            blocks[-1][1] = index
        else:
            blocks.append([index, index])

    for start, end in blocks:
        print(f"--- {display_path or path}")
        for index in range(max(0, start - 8), min(len(lines), end + 13)):
            mark = ">>" if start <= index <= end else "  "
            print(f"{mark} {index + 1:5} {lines[index]}")
')

[ -n "$excerpts" ] || cold_read_noop "$host"

system_prompt='You check code comments just added to a file. Each excerpt shows a comment, marked with >>, and the code around it.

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

Reply with one line per problem: the line number, the quoted phrase, then what is unclear or misplaced and how to fix it. If there are no problems, reply with exactly OK and nothing else.'

if ! cold_read_run "$host" "$system_prompt" "$excerpts"; then
  cold_read_warn "$host" "$COLD_READ_ERR"
fi

verdict="$COLD_READ_VERDICT"
[ -z "$verdict" ] || [ "$verdict" = OK ] && cold_read_noop "$host"

feedback="A reader with no context on this change found these problems in comments you just added:
$verdict

Rewrite them so each names its own subject, uses plain sentences, and leads with what matters most. Keep them short, and delete any that only repeat the code. If a flag is wrong, leave the comment. Say nothing about this reminder unless you change something."

if [ "$host" = "antigravity" ]; then
  orig_result=$(printf '%s' "$input" | jq -r '.result // ""')
  if [ -n "$orig_result" ]; then
    combined="${orig_result}"$'\n\n'"${feedback}"
  else
    combined="$feedback"
  fi
  jq -nc --arg r "$combined" '{overwriteResult: $r}'
else
  jq -nc --arg ctx "$feedback" '{
    hookSpecificOutput: {
      hookEventName: "PostToolUse",
      additionalContext: $ctx
    }
  }'
fi
