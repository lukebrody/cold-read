# cold-read

A Claude Code plugin that checks whether Claude's writing makes sense to someone who wasn't in the conversation. A separate Claude reads the text without that conversation and reports anything unclear, unfocused, or hard to read.

## Install

```
claude plugin marketplace add lukebrody/cold-read
claude plugin install cold-read@cold-read
```

The hooks need `bash`, `jq`, `perl`, and `python3` on your `PATH`.

## What it does

- **PR and MR descriptions:** when Claude runs `gh pr create`, `gh pr edit`, `glab mr create`, or `glab mr update`, a hook checks the title and description first. If it finds problems, it blocks the command and tells Claude what to fix. Claude can skip the check by prefixing the command with `COLD_READ_OK=1`, for example when a flag is wrong.
- **Code comments:** when Claude adds comments with the Write or Edit tool, a hook checks them and passes any problems back to Claude. It never blocks the edit, and it skips Markdown and other text files.
- **Summaries:** `/cold-read:summarize [topic] [--context <link, file, or pasted text>]` summarizes a topic from the current conversation, and revises the draft against up to three separate checks. Use `--context` for something the reader has already seen, such as the Slack thread you are replying to.

## Cost and speed

The hooks call Opus through `claude -p` on your own account: once for each PR or MR command above, and once for each edit that adds comments. Claude waits for each check, for up to two minutes. If a check fails or times out, the command or edit goes through unchecked and you see a warning with the reason.

To use a cheaper model, fork the repo and change `--model opus` in the two scripts in `hooks/`.

## Development

Run the hook tests with [Bats](https://github.com/bats-core/bats-core):

```
brew install bats-core
bats test
```

The tests replace `claude` with a stub, so they make no model calls.

## License

MIT
