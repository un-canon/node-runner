# ADR-0003: The registration token is used once and never stored

- Status: accepted

## Context

A runner joins a repository (or an organization) with a registration token that only an admin of that repository
can create. Usually the admin and the machine's owner are different people: the admin should not need an account on
the machine, and the owner should not need access to the repository. A token is valid for one hour and can register
any number of runners in that hour, so a copy left on disk, in a shell history, in a process list or in a log is a
way in for whoever finds it.

## Decision

- The admin creates the token (the repository's Settings > Actions > Runners > New self-hosted runner page, or
  `POST /repos/OWNER/REPO/actions/runners/registration-token`) and hands it to the owner, who types it when the
  installer asks. The prompt reads from the terminal without echo; `--token-stdin` reads it from standard input for
  automation. A `--token` option does not exist: the installer refuses it, so the token never sits in a shell
  history or in `ps`.
- The token travels inside the setup script that node-runner pipes into a short-lived container, and reaches the
  runner's `config.sh` only through its environment (`ACTIONS_RUNNER_INPUT_TOKEN`), never as an argument. It is
  checked to be letters and digits only before it is placed in that script.
- Nothing that node-runner writes (its configuration, the unit, the container) contains the token. The runner keeps
  only the credentials GitHub issues at registration, as GitHub's own installer does.
- Every registration carries the label `node-runner` before the owner's own (since 0.3.0), so that tools can tell
  node-runner's runners from others in GitHub's list. Labels choose where jobs run; they grant nothing. GitHub cannot
  rename a runner: a new name is a new registration, with a new token, and the old entry is deleted on GitHub.
- Removing access is done on GitHub: deleting the runner in the repository's settings stops it at once, whatever
  happens on the machine. `node-runner unregister` and `uninstall` remove it from the machine; they ask for a removal
  token only with `--token-stdin`, and otherwise say where to delete the runner on GitHub.

## Consequences

- The end-to-end test registers with a random token and fails if that token is found in any file node-runner
  wrote, in the journal, in a process environment, or in `config.sh`'s arguments.
- Owners never get any access to the repository beyond what the runner itself has.
- An admin who loses trust in a machine deletes its runner on GitHub; nothing on the machine can prevent that.
