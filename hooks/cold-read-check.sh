#!/usr/bin/env bash
# Blocks PR/MR titles and descriptions that are hard to read, unfocused, or only make sense with the writer's context.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=hooks/cold-read-run.sh
source "$SCRIPT_DIR/cold-read-run.sh"

input=$(cat)
host=$(cold_read_detect_host "$input")

[ "${COLD_READ_ACTIVE:-}" = "1" ] && cold_read_noop "$host"

if [ "$host" = "antigravity" ] && [ "$(printf '%s' "$input" | jq -r '.hookEventName // ""')" = PostToolUse ]; then
  pending=$(cold_read_pending_warning)
  [ -f "$pending" ] || cold_read_noop "$host"
  cold_read_append_result "$(cat "$pending")"
  rm -f "$pending"
  exit 0
fi

if [ "$host" = "antigravity" ]; then
  cmd=$(printf '%s' "$input" | jq -r '.toolCall.args.CommandLine // ""')
else
  cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""')
fi
cwd=$(printf '%s' "$input" | jq -r '.cwd // ""')

printf '%s' "$cmd" | grep -Eq '\bgh +pr +(create|new|edit)\b|\bglab +mr +(create|new|update)\b' || cold_read_noop "$host"
printf '%s' "$cmd" | grep -q 'COLD_READ_OK=' && cold_read_noop "$host"

deny() {
  if [ "$host" = "antigravity" ]; then
    jq -nc --arg reason "$1" '{
      decision: "deny",
      reason: $reason
    }'
  else
    jq -nc --arg reason "$1" '{
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "deny",
        permissionDecisionReason: $reason
      }
    }'
  fi
  exit 0
}

# A paragraph that opens with a pronoun or "So" leans on a noun from the title or the conversation.
opener=$(printf '%s' "$cmd" | perl -ne '
  BEGIN { $prev = "" }
  print "$1\n" if ($prev =~ /^\s*$/ || $prev =~ /<<-?\x27?\w+\x27?\s*\)?\s*$/) && /^\s*((So|Both|This|These|That|Those|It|They|Here)\b.{0,40})/;
  print "$1\n" while /(?:--body|--description|--message|\s-[bdm])[ =]+["\x27]((So|Both|This|These|That|Those|It|They|Here)\b.{0,40})/g;
  $prev = $_;
')
if [ -n "$opener" ]; then
  deny "Not run. These paragraphs open with a word that points back at something the paragraph never names: $(printf '%s' "$opener" | paste -sd '|' - | sed 's/|/; /g'). Readers often see the description without the title, so name the subject in the paragraph itself, then rerun."
fi

files=""
while IFS= read -r path; do
  [ -n "$path" ] || continue
  resolved="$path"
  if [[ "$path" != /* ]] && [ -n "$cwd" ]; then
    resolved="$cwd/$path"
  fi
  [ -f "$resolved" ] && files+=$'\n\n'"Contents of $path:"$'\n'"$(cat "$resolved")"
done < <(printf '%s' "$cmd" | perl -ne 'print "$2\n" while /(--body-file|--description-file|--file|-F)[ =]+["\x27]?([^\s"\x27]+)/g')

system_prompt='You check the wording of a pull request or merge request before it is posted. The input is the shell command that posts it, plus the contents of any file it reads the text from. Judge only the title and the description. Do not comment on the command itself.

Read as a reviewer who knows the project but has not seen this change, its diff, or the conversation that produced it. Many readers see the body without the title, so the body must make sense with the title removed. The title must make sense on its own too.

Go sentence by sentence, title included. For each one, ask whether you could restate it precisely without guessing. Flag it when:
- a word like "it", "its", "both", "this", "these", "that", "so", "they" points at something not named earlier in the same body (the title does not count for the body)
- the sentence only parses as a continuation of the title
- two readings are plausible, for example whether something is new in this change or already existed
- it uses a term coined for this change and never defined
- it is the title, and it describes the effect in vague everyday words when the body names a specific mechanism, setting, or component that the title could have named

Then read the text as a whole. Flag it when:
- a sentence has to be read twice because it is long, packs in several ideas, stacks nouns or nests clauses, or uses an obscure word where a plain one would do
- it spends space on things the reader does not need, such as a list of files touched, a restatement of the diff, or incidental details, while the main point is thin or buried
- the body does not lead with the most important point, or gives minor details the same weight as major ones
- the body reads as a list of disconnected facts, so the reader cannot tell how the problem, the decision, and the evidence relate

A title alone, or a title with a sentence or two, is enough for a small change. Do not ask for a body, more detail, or background. Only flag problems that a careful reader would notice, not wording you would merely have chosen differently. Do not flag tone or established technical terms.

Reply with one line per problem: the quoted phrase (or "whole text"), then what is unclear or misplaced and how to fix it. If there are no problems, reply with exactly OK and nothing else.'

payload=$(printf 'Shell command:\n%s%s' "$cmd" "$files")

if ! cold_read_run "$host" "$system_prompt" "$payload"; then
  cold_read_warn "$host" "$COLD_READ_ERR"
fi

verdict="$COLD_READ_VERDICT"
[ -z "$verdict" ] || [ "$verdict" = OK ] && cold_read_noop "$host"

deny "Not run. A reader with no context on this change found these problems in the text:
$verdict

Rewrite the text so it stands on its own, uses plain sentences, and leads with what matters most, then rerun. Prefer cutting and reordering to adding. If a flag is wrong, for example because the phrase is project vocabulary any reviewer would know, rerun prefixed with COLD_READ_OK=1."
