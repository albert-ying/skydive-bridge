# skydive-bridge

Let AI agents hand Mac screen tasks to OpenAI Skydive.

OpenAI Skydive is a Mac app that does tasks on your screen when you speak or type to its launcher. It can work in any app with your logins, but it has no API, so an agent such as Claude Code or Codex cannot call it. skydive-bridge gives agents one command:

```bash
skydive ask --wait "Download the November statement from the bank website as PDF."
```

The command writes the task into a queue folder, opens Skydive's launcher, hands it one instruction, and waits until Skydive has done the task and written down what it did.

![An agent runs skydive ask --wait; Skydive takes the task from the queue and saves hello.txt](docs/demo.gif)

The animation replays a run recorded on 17 December 2026: the command, the lines it printed and Skydive's Result are copied from that run with the home folder written as ~, and the clock is compressed. [MP4](https://github.com/albert-ying/skydive-bridge/releases/download/v0.1.0/skydive-bridge-demo.mp4); source in `demo/`.

## How it works

- **The queue.** Each task is a Markdown file in `~/Skydive/inbox/`. `~/Skydive/README.md` tells Skydive how to work through the queue: move a task to `running/`, do it, append a `## Result` section with what it did and the paths of the files it saved, and move it to `done/` or `failed/`.
- **The trigger.** Skydive Kick, a small Swift app, opens the launcher with the shortcut Skydive stores in its settings and hands it one instruction that sends Skydive to the queue's README. When Skydive gives the launcher's text box keyboard focus, the trigger writes "Run my Skydive task queue: open /Users/you/Skydive/README.md and follow its steps." into the box through the macOS Accessibility API, reads it back, and sends Return to Skydive's process alone. Skydive often leaves a launcher that a program opened without focus, and nothing sent from outside gives it focus later. The trigger then says "Run my Skydive task queue. Open the README file in the Skydive folder in my home folder, and follow its steps." with `say`, for the launcher's microphone. Apart from the launcher shortcut, which Skydive catches, no key goes to the app in front.
- **The command.** `skydive ask` queues a task and starts the trigger at once; `--wait` follows the task file until it reaches `done/` or `failed/` and prints its Result. `skydive kick` starts the trigger on the tasks already waiting, and an optional launchd job starts it every 30 minutes for tasks queued with `--later`.

## Safety checks

The trigger presses the shortcut and hands over the instruction only when:

- the screen is unlocked and Skydive is running with no window on screen, so it never cuts into a task Skydive is doing or a launcher someone opened;
- the stored shortcut holds Control or Command, so the press cannot type a character into another app;
- nobody has pressed a key for 10 seconds (3 minutes of no input at all for a scheduled run), because a launcher that gets keyboard focus would catch someone's typing. A run started by hand waits up to 30 seconds for that pause. With `--input voice`, and for the `--probe` run below, the trigger presses without waiting for it.

Before Return it checks that the box still holds exactly the instruction, that Skydive reports the box as focused, and that no key was pressed since the launcher opened. In the default auto mode, when the box is missing, does not take the text or lacks focus, the trigger clears it and speaks the instruction. Text that someone already typed into the box is left alone, and nothing is handed over; when the box changed, a key was pressed or Skydive did not take the text after Return, the trigger clears the box and hands nothing over. A scheduled run stops after two runs on the same tasks without progress, and a missing permission or a stuck queue shows a notification at most once a day.

The queue README tells Skydive to stop and record what it needs instead of typing a password or one-time code, deleting anything, changing a permission or a privacy or security setting, or accepting terms. It pays only for an item and amount the task names, and it sends a message, posts or submits a form only when the task contains the line `send: approved` and the exact text; otherwise it leaves a draft.

## Install

Requirements: macOS 26 or later (Skydive needs it), the Xcode command line tools (`xcode-select --install`), and Skydive installed, signed in and running. Tested with Skydive 26.1214 on macOS 27 in December 2026.

```bash
git clone https://github.com/albert-ying/skydive-bridge
cd skydive-bridge
scripts/install.sh
```

The install creates `~/Skydive`, builds and signs `~/Applications/Skydive Kick.app`, links the `skydive` command into `~/.local/bin`, and asks macOS once for the Accessibility permission. Choose Open System Settings and switch Skydive Kick on under Privacy & Security > Accessibility. If `~/.local/bin` is not on your PATH, the install says so; add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc` and open a new terminal.

Then check the install. It should print no FAIL line:

```bash
scripts/install.sh check
```

Open the launcher once. `~/Skydive/logs/kick.log` then says whether it had a text box, and about a minute later how long it took to close by itself; the trigger skips other runs until then.

```bash
open -n -g -a "$HOME/Applications/Skydive Kick.app" --args --probe
```

Send a test task, and take your hands off the keyboard after pressing Return:

```bash
skydive ask --wait "Open TextEdit, write the line Hello from skydive-bridge, and save it as hello.txt in this task's save_to folder."
```

Optionally, add the half-hourly run that starts tasks queued with `--later`:

```bash
SKYDIVE_SCHEDULE=on scripts/install.sh
```

With an Apple Development certificate in the keychain, the app is signed with it and keeps its permission when it is rebuilt. Without one it is signed ad hoc; macOS then ties the permission to one build, and after a rebuild `install.sh` asks again. `scripts/install.sh uninstall` removes the app, the schedule, the command link and the permission entry, and keeps the queue.

## Use from an agent

Any agent that can run a shell command can use `skydive`. This folder is also a skill: link it into `~/.claude/skills/skydive` (Claude Code) or your agent's skills folder, and the agent reads `SKILL.md` for how to write a task and read the result.

| Command | What it does |
|---|---|
| `skydive ask [--title T] [--save-to DIR] [--input MODE] [--wait] [--timeout S] [--later] "task"` | queue a task and start Skydive on it |
| `skydive kick [--input MODE]` | start Skydive on the tasks waiting in `inbox/` now, adding none |
| `skydive send [--input MODE] "text"` | hand any instruction to the launcher now, outside the queue |
| `skydive wait TASK [--timeout S]` | wait for a queued task and print its Result |
| `skydive status` | list the queue |
| `skydive check` | check the app, its permission, Skydive and its shortcut, and the schedule |

`--input auto` (the default) types when the launcher's box has focus and speaks otherwise, `--input text` never speaks and hands nothing over without focus, and `--input voice` always speaks. `--input` applies only to the handover the command starts now; the scheduled run, which also starts tasks queued with `--later` or left in `inbox/` by exit 2, uses auto.

Exit codes:

| Exit | Meaning |
|---|---|
| 0 | started or sent; with `--wait`, done |
| 1 | failed (with `--wait`, the task is in `failed/`), or the trigger cannot run on this Mac; `skydive check` says why. A task queued before that stays in `inbox/`, so do not ask again |
| 2 | `--later` was given, or not started now: a key was pressed in the last 10 s, the screen is locked, Skydive shows a window or is still on a task, another trigger run is in progress, or the handover failed. The task stays in `inbox/`, and `skydive kick` starts it later; with `--wait` the command keeps waiting if the schedule is installed or Skydive may already be working through the queue |
| 124 | still waiting at the timeout; the task stays queued |

## Limits

- Skydive works on your screen. A task started while you work interrupts you, so agents should ask first or use `--later`, which needs the schedule.
- The trigger relies on Skydive's current launcher: a window titled "Skydive Launcher", an editable text area in it, and an "Expand voice input" button that shows the text area. A Skydive update or another interface language can change them; the trigger then speaks the instruction, or with `--input text` refuses and logs why.
- A spoken handover needs the Mac's speakers to reach its microphone. With headphones on or another output device chosen, Skydive does not hear the sentence. The trigger raises a muted or quiet volume for the sentence and puts it back after. The spoken sentence names `~/Skydive`, so a queue in another folder (`SKYDIVE_QUEUE`) needs `--input text` on every `skydive ask` and `skydive kick`, and the schedule, whose handover is usually spoken, does not serve it.
- After a task, and after a failed handover, the launcher can stay open for minutes, and while any Skydive window is up the trigger waits. Press the launcher shortcut twice, a few seconds apart, to close it.
- Skydive pauses at its own approval prompts and usage checkpoints. Nobody answers them in an unattended run, so such a task waits until you are back.
- Nothing runs while the Mac is locked or asleep.

skydive-bridge is not affiliated with OpenAI.

## License

MIT
