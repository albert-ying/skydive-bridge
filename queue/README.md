# Skydive task queue

This folder is `~/Skydive`, at the top of the home folder (not `~/Documents/Skydive`). It holds tasks that the user or their AI agents left for you. Work through them, write down what you did, and stop when the inbox is empty.

## Folders

- `inbox/` holds waiting tasks, one Markdown file each. File names start with the date and time they were written.
- `running/` holds the task you are working on.
- `done/` holds finished tasks with your result.
- `failed/` holds tasks you could not finish, with the reason.
- `files/` holds what the tasks produce, one subfolder per task.
- `TEMPLATE.md` shows how a task is written.

## Each run

1. If `running/` holds a task, an earlier run stopped partway. Look at what it reached (its `## Result` notes, its `files/` folder, the website) and either finish it or move it to `failed/` with the reason.
2. Take the oldest file in `inbox/`. Move it to `running/` before you start.
3. Do what it asks on this Mac, with the apps and the browser logins on this Mac.
4. Add a `## Result` section at the end of the task file. Say what you did, give the full path of every file you saved, and name anything the user should check. Then move the file to `done/`.
5. If you cannot finish, write the reason and what you need under `## Result` and move the file to `failed/`.
6. Take the next task. Stop when `inbox/` is empty or after about 45 minutes; the queue starts you again later.

If the user starts using the Mac while you work, stop at a safe point, note how far you got under `## Result`, and leave the task in `running/`.

## Files

Save or move every download into `files/<task file name without .md>/`, unless the task gives a `save_to:` folder. Keep the file names the website gives. Leave nothing behind in `~/Downloads`.

## Stop and ask instead

Move the task to `failed/` and say what is needed when a step would require you to:

- type a password or a one-time code (sign in only through saved logins or autofill);
- pay or buy anything whose item and amount the task does not name;
- delete files, emails, events or accounts;
- change a permission, a sharing setting, or a privacy or security setting of the Mac, an app or an account;
- go beyond what the task names, such as a second account, another recipient or a follow-up step it does not ask for;
- send an email or message, post, or submit a form in the user's name, unless the task says `send: approved` and gives the exact text (otherwise leave a draft and say where it is);
- accept terms, sign a declaration or give consent for the user.

Material marked `confidential` in a task stays on this Mac. Do not paste it into any website or chat.
