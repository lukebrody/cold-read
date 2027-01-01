# cold-read

A plugin for Claude Code, Antigravity, and Codex that checks whether the agent's writing makes sense to someone who wasn't in the conversation. A separate reader checks the text without that conversation and reports anything unclear, unfocused, or hard to read.

## Install

### Claude Code

```
claude plugin marketplace add lukebrody/cold-read
claude plugin install cold-read@cold-read
```

### Antigravity

Clone this repository and install it:

```
agy plugin install /path/to/cold-read
```

Or register the directory in `~/.gemini/config/plugins.json` (or `.agents/plugins.json` for a single workspace).

### Codex

```
codex plugin marketplace add lukebrody/cold-read
codex plugin add cold-read@cold-read
```

Or install from a local clone:

```
codex plugin marketplace add /path/to/cold-read
codex plugin add cold-read@cold-read
```

On first use, Codex asks you to review and trust the plugin's hooks via `/hooks`.

The hooks need `bash`, `jq`, `perl`, and `python3` on your `PATH`.

## What it does

- **PR and MR descriptions:** when the agent runs `gh pr create`, `gh pr edit`, `glab mr create`, or `glab mr update` (`Bash` in Claude Code and Codex, `run_command` in Antigravity), a hook checks the title and description first. If it finds problems, it blocks the command and tells the agent what to fix. The agent can skip the check by prefixing the command with `COLD_READ_OK=1`, for example when a flag is wrong.
- **Code comments:** when the agent adds comments (`Write`/`Edit` in Claude Code, `apply_patch` in Codex, `write_file`/`edit_file` and IDE edit tools in Antigravity), a hook checks them and passes any problems back to the agent. It never blocks the edit, and it skips Markdown and other text files.
- **Summaries:** `/cold-read:summarize [topic] [--context <link, file, or pasted text>]` (or `$cold-read:summarize` in Codex) summarizes a topic from the current conversation, and revises the draft against up to three separate checks. Use `--context` for something the reader has already seen, such as the Slack thread you are replying to.

## Cost and speed

Each host runs the cold-read check through its own CLI on your account:

- **Claude Code:** calls Opus through `claude -p`.
- **Antigravity:** calls your configured model through `agy` in print mode, with a temporary agent that has no file, command, or web tools and denies MCP calls.
- **Codex:** calls your configured model through `codex exec` (with hooks, the shell, plugins, MCP servers, memories, subagents, and web search disabled, in a read-only sandbox).

The agent waits for each check, for up to two minutes. If a check fails or times out, the command or edit goes through unchecked and you see a warning with the reason. In Antigravity, the warning is added to the tool result, where the agent sees it.

To override the model or CLI backend without editing the scripts, set `COLD_READ_MODEL` (for example, a cheaper or faster model) or `COLD_READ_BACKEND` (`claude`, `antigravity`, or `codex`).

## Development

Run the hook tests with [Bats](https://github.com/bats-core/bats-core):

```
brew install bats-core
bats test
```

The tests replace `claude`, `codex`, and `agy` with stubs, so they make no model calls.

## License

MIT
