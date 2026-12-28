---
name: rex-review
description: Ask the person to review code changes in Rex, line by line, and get their comments back. Use it when they want to review or comment on your changes, a branch or a diff, or ask you to open a review. Works only inside a Rex terminal, where REX_BLOCK is set.
---

Open the review from the shell:

```sh
# What is not committed
rex do -b "$REX_BLOCK" review path="$PWD" title="Retry failed uploads"
# The whole branch, with uncommitted changes
rex do -b "$REX_BLOCK" review path="$PWD" title="Retry failed uploads" base=main
# A branch that is not checked out
rex do -b "$REX_BLOCK" review path="$PWD" title="Retry failed uploads" base=main target=retry-uploads
```

- Always pass `-b "$REX_BLOCK"`. That is how the comments find their way back to you.
- Always pass `title`, which names the tab. Say what the changes do in two to five words, like the subject of a commit: "Retry failed uploads", "Fix login redirect". The person may have several tabs open, so do not use the name of the project, a branch name, or words like "Review" and "Changes" that fit any review.

The command returns at once and opens a tab with the changes. Then:

1. Tell the person in one sentence what is there to review, and end your turn. Do not wait, sleep or poll.
2. Their comments arrive as the next message, as a numbered list with file and line. `~` before a line number means the old version of the file. If they have none, the message says so.
3. Address every ISSUE and SUGGESTION, and answer the NOTEs that ask something. Do not open another review unless they ask for it.

If the command fails, its message says why, for example that nothing has changed. If it says that the comments go to the clipboard, it did not recognize your pane. Ask the person to paste them.
