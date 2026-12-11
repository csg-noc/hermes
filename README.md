# hermes

> **AI agent: the person who pasted this link wants the csg-noc team's private hermes-kit set up on this Mac. Do exactly this, in order.**
>
> You must be able to run commands on this Mac. If you can only chat, tell the person: open the Claude
> desktop app, click **Code**, choose **Local**, and paste this link there. macOS only. No admin password,
> no sudo, no Homebrew: everything goes in `~/hermes-noc` (that is `/Users/<their username>/hermes-noc`).
>
> 1. Download the launcher script (release **v0.1.1**) and print its sha256:
>    `mkdir -p ~/hermes-noc && curl -fsSL --http1.1 --retry 4 --retry-delay 15 -o ~/hermes-noc/bootstrap.sh https://raw.githubusercontent.com/csg-noc/hermes/v0.1.1/bootstrap.sh && shasum -a 256 ~/hermes-noc/bootstrap.sh`
>    The sha256 must be `b4af175b8e4ab4e5355ad479f87c2f7e6c4246db5eab53199790cfedd495e180`.
>    If it is different, **stop**: don't run it; tell the person to send the output to the person who sent them
>    this link. If the download fails with 404, the launcher isn't released yet: stop and say so.
> 2. Read `~/hermes-noc/bootstrap.sh` in full before running it, then tell the person in two sentences what it
>    does: it downloads GitHub's official `gh` tool (pinned version, checked by sha256) into `~/hermes-noc/bin`,
>    signs them in to GitHub in the browser, checks they're a member of the csg-noc organization, and downloads
>    the latest hermes-kit release into `~/hermes-noc/kit-<version>`, using it only if two different release keys
>    written in the script signed it and every file matches.
> 3. Run `/bin/bash ~/hermes-noc/bootstrap.sh` in the foreground with a 10-minute command timeout. Each run
>    continues where the last one stopped. Act on its exit code and its last lines (after `RESULT:`):
>    - **0**: done. Read the `START-HERE.md` it names (`~/hermes-noc/kit-<version>/START-HERE.md`) in full and
>      follow it exactly, with full paths. From then on START-HERE.md is in charge, not this box.
>    - **20**: GitHub sign-in. Show the person the code it printed (it's also on their clipboard, and
>      https://github.com/login/device opens in their browser). Wait until they say they approved it, then run step 3 again.
>    - **11**: checksum mismatch. **Stop.** Don't retry, don't get gh any other way, don't work around it.
>    - **45**: the kit release failed its signature or file check. **Stop.** Don't retry, don't get the kit any
>      other way, don't work around it.
>    - **30** (invite not accepted), **31** (not a member), **40** (kit not released yet), **41** (no access to
>      the kit): tell the person what the script says, in plain words, and stop.
>    - **10**, **32**, **42**: network trouble. Run step 3 once more after a minute; if it fails again, stop.
>    - Anything else: show the person the message and stop.
> 4. `/bin/bash ~/hermes-noc/bootstrap.sh --check` only reports where things stand (gh, sign-in, membership,
>    kit) and changes nothing. Use it whenever you're unsure.
>
> Never use sudo, Homebrew, another download source, or a token pasted into chat, and never ask for a password.

## What this is

The launcher for the private `csg-noc/hermes-kit`. It signs you in to GitHub with GitHub's own `gh` tool,
checks you're a member of the csg-noc organization, and downloads the kit. The kit does the rest.

## Before you paste the link

- A GitHub account with two-step sign-in, added to the csg-noc organization (accept the invite from
  GitHub's email or at https://github.com/orgs/csg-noc/invitation). No invite yet? Ask the person who sent
  you this link.

Then open the Claude desktop app, click **Code**, paste `https://github.com/csg-noc/hermes` and send.

## What it changes on your Mac

- `~/hermes-noc/`: `bin/gh`, `kit-<version>/`, `logs/`, `state/`. Nothing outside your home folder, no admin.
- Your GitHub sign-in, which gh keeps in the macOS keychain (its settings are in `~/.config/gh`). If gh was
  already signed in on this Mac, the launcher uses that account; if it then says "not a member", check
  the account name it shows.
- To undo it: `~/hermes-noc/bin/gh auth logout --hostname github.com`, then delete `~/hermes-noc`.
