---
name: skydive
description: Hand a task that needs this Mac's screen (a download from a logged-in website, clicks in a web portal or a desktop app, a setting) to OpenAI Skydive with the `skydive` command, and read back what Skydive did. Use when the user says "give it to Skydive" or "ask Skydive", or when a browser or desktop step is out of reach for the agent.
---

# Hand tasks to Skydive

OpenAI Skydive is a Mac app that does tasks on the screen when someone speaks or types to its launcher. It has no API. The `skydive` command reaches it the way a person does: it writes the task into a queue folder (`~/Skydive`), opens Skydive's launcher and hands it one instruction (typed when the launcher has keyboard focus, spoken otherwise), which sends Skydive to the queue's README and from there to the task.

## Ask

```bash
skydive ask --from <agent name> --wait --timeout 1800 "What to do, where to start, and what counts as done."
```

- `--title T` sets the task's one-line title (default: the first line of the text).
- `--save-to DIR` names the folder for what the task produces (default `~/Skydive/files/<task name>/`).
- `--later` only queues the task. The half-hourly schedule, if installed (`skydive check` prints `schedule loaded`), starts it once the Mac has been idle for 3 minutes; without the schedule it waits until `skydive kick` or the next `skydive ask` without `--later` starts it.
- `--input text` keeps the Mac silent: the instruction is typed or not handed over at all. The default, `auto`, speaks it when Skydive leaves the launcher's box without keyboard focus. `--input` applies only to a run started now; a task the schedule starts later is handed over in auto mode, and `--later` refuses `--input`.
- `-` as the text reads it from standard input.

Write the task so that a stranger at the keyboard could do it: the site or app, the account, the menu path if you know it, the exact file wanted, and where it goes. One task per call. Never put a password or a one-time code in a task. Skydive pays only for an item and amount the task names, and sends a message, posts or submits a form only when the task contains the line `send: approved` and the exact text; otherwise it leaves a draft. It always stops before a deletion, a permission or settings change, or accepting terms, and writes down what it needs. Write an approved payment or send into the task that way.

## Read the result

With `--wait` the command prints the path of the finished task file and its `## Result` section, in which Skydive says what it did and gives the full path of every file it saved. Open or check those files before you tell the user the task is done. Without `--wait`, use `skydive wait <task file name>`.

| Exit | Meaning |
|---|---|
| 0 | started (with `--wait`: done) |
| 1 | failed (with `--wait`, the task is in `failed/`), or the trigger cannot run on this Mac; `skydive check` says why. A task queued before that stays in `inbox/`: do not ask again, and tell the user |
| 2 | `--later` was given, or not started now: a key was pressed in the last 10 s, the screen is locked, Skydive shows a window or is still on a task, another trigger run is in progress, or the handover failed. The task stays in `inbox/`, and `skydive kick` starts it later; with `--wait` the command keeps waiting if the schedule is installed or Skydive may already be working through the queue |
| 124 | still waiting at the timeout; the task stays queued |

On exit 2 or 124, tell the user the task is queued and what holds it (the printed lines say). Do not ask again: `skydive kick` starts the waiting tasks later without adding one.

## Other commands

- `skydive kick` starts Skydive on the tasks waiting in `inbox/`, adding none.
- `skydive send "text"` hands any instruction to the launcher now, outside the queue; nothing records a result.
- `skydive status` lists the queue; `skydive check` checks the app and its permission, Skydive and its shortcut, and the schedule.

Skydive works on the user's screen with their apps and logins, so it interrupts whoever is at the Mac. Tell the user before you start a task while they are working, or use `--later` when the schedule is installed. After a task, Skydive's launcher can stay open for minutes, and the next `skydive ask` then exits 2 until it closes.
