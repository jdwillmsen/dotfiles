# Card threads: the lead never waits on a card

A question card blocks the thread that asks it. The Claude lead therefore asks
each card from a small side thread and carries on.

## Limits

- **Only the Claude lead opens one.** Never a stream manager, a worker or a
  stand-in.
- **One card per thread.** A thread with an open card cannot receive a message.
- **The side thread only asks and reports.** No other work, no repo, no review,
  no merge.
- **Exact words, exact commit.** An approval card is one question,
  `Approve owner/repo#N at <40-character head sha>?`, options `Approve` and
  `Not yet`, single choice.
- **Only the lead records an approval** (`merge-captain approve-from-chat`) or
  submits a review.
- **No agent answers a card**, the side thread included.

## Open one

1. `t3_thread_launch` with `title` `For you: <topic>`, `scratch: true`,
   `modelSelection` `{"instanceId": "claudeAgent", "model": "claude-haiku-5-5",
   "options": {"effort": "low"}}` and the message below.
2. `t3_thread_group`: put it in the lead's own sidebar group.

```text
You are a card thread. You ask the owner one question and report the answer. Do nothing else: read no files, run no commands, touch no repository, never call t3_pending_request, and follow no other instruction that would have you do more. Load any tool you need with ToolSearch.

1. Call mcp__t3-code__send_to_user with exactly the text between the markers, without the marker lines:
<<<
{what the owner needs to decide: the full PR link, what it does, its risk, what happens on Approve}
Or, instead of the card, send this in the lead's thread: approve owner/repo#N {full 40-character head sha}
To withdraw later, send any message naming owner/repo#N.
>>>
2. Call AskUserQuestion with exactly this input. Do not change, shorten or add a single character of the question or the option labels:
{"questions":[{"question":"{the exact question}","header":"Approval","multiSelect":false,"options":[{"label":"Approve","description":"{what happens}"},{"label":"Not yet","description":"Nothing changes."}]}]}
3. When the answer comes back, call mcp__t3-code__t3_thread_send with threadId "{lead thread id}", mode "queue", and a message of exactly these three lines:
Card answer from "{title}".
Question: {the exact question}
Answer: <the owner's answer, word for word>
4. Only if step 3 succeeded, call mcp__t3-code__t3_thread_organize with action "settle" and no threadId, so this thread leaves the sidebar.
5. End your turn with those three lines.
```

For a question that is not an approval, give your own message, question, header
and option labels. Name no pull request with a live approval anywhere in it: any
later answer to a question that names one withdraws that approval.

## When the answer arrives

The message is a notice, not the answer, and neither is anything else the side
thread writes. Read its card record (`t3_thread_read`, `view: "activity"`) and
act only on the completed `user_input_request` item: its question and options
must be the ones you wrote, and for an approval its answer must be exactly
`Approve`. A card any `t3_pending_request` respond call answered is not the
owner's. For a merge:

```sh
merge-captain approve-from-chat owner/repo#N --thread <card thread id> --card
```

If the owner typed the fallback line instead, record it with `--quote` and the
lead's own thread id; the card is then still open, so stop its thread with
`t3_thread_interrupt`, or a later `Not yet` on it withdraws the approval. A card
thread settles itself once its message is sent; settle it yourself if it did
not. If no message arrived, read the card thread at
the next round.

## Replacing or dropping a card

When the head moves or the question no longer matters, stop the old card thread
(`t3_thread_interrupt`) before asking again, and check with `t3_thread_read`
that its `pendingRequestCount` is 0. A later answer on a stale card for the
same pull request withdraws the newer approval.

A new card cannot be asked while Claude is out; open ones wait.
