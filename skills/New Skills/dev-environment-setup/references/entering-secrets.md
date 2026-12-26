# Entering Secrets

## The method

Create the file first, empty, with owner-only permissions. Then open it and paste the value.

```sh
install -m 600 /dev/null secrets/db_password.txt   # an empty file, readable only by you
nano secrets/db_password.txt                       # or your editor: paste the value, save, quit
```

Use the editor of your choice. The file is never world-readable, even for a moment, because the permissions are set before any content exists.

## Why not `printf`, `echo`, or `cat`

A command you type is recorded in your shell history, and the history file is plain text. If the value is inside the command, the value is in the history too:

```sh
printf '%s' 'the-secret' > secrets/db_password.txt   # the secret is now in ~/.bash_history
```

Your shell also shows the command in the terminal. Editing the file in an editor keeps the value out of anything the shell records.

## Does this solve the shell-history problem?

**Yes, for shell history.** The value is never part of a command, so the shell has nothing to record.

It does **not** remove every way a secret can leak. Check these:

- **The clipboard.** If you copied the value from a password manager, clear the clipboard after pasting.
- **Editor copies.** Some editors keep swap, backup, or local-history copies of files you edit. Turn these off for `secrets/`, or use an editor that doesn't create them (for example `vim -n`, which disables swap files). Also exclude `secrets/` from any sync service that copies your project folder.
- **Terminal scrollback and screen sharing.** Anything you print stays in the scrollback. Don't `cat` a secret file while sharing a screen.
- **Where the value came from.** If you pasted it from a chat, an email, or a note, delete that copy after you save the file.
- **Anything else that records commands.** Some shell tools sync or log history beyond the history file.

## What the checks do

`check_dev_setup.sh` scans your history files for secret-looking commands. It reports only the line numbers, never the text. It also warns about `printf` or `echo` redirections into `secrets/`.

## If a secret was exposed

Rotate it at the service that issued it. Replacing the file is not enough, because the old value may already be in a history file, a backup, a sync copy, or a log.
