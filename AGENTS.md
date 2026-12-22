# node-runner development rules

Shared by people and agents (CLAUDE.md imports this file with `@AGENTS.md`). node-runner is one bash script that
runs as root on machines belonging to other people, so every change is a security change: read the ADRs first.

## What to read first

| Task | Read first |
| --- | --- |
| Before any change | `LESSONS.md` (mistakes not to repeat); the hard rules below |
| Isolation, network rules, limits, the container | `docs/adr/0002-container-per-node.md` |
| Registration, tokens, removal | `docs/adr/0003-registration-token.md` |
| Updates, automatic updates, releases | `docs/adr/0004-automatic-updates.md`, `.github/workflows/release.yml` |
| Reports to a monitor, the faults, the report key | `docs/adr/0007-reports-to-a-monitor.md`; the judge is `report_judge` (pure, unit-tested), the stand-in monitor `tests/fake-monitor.sh` |
| Several repositories on a node: their users, the start script's capabilities, one job at a time | `docs/adr/0008-a-user-per-runner-and-one-job-at-a-time.md`; the start script, `supervise_script` and the job hooks are written into the container by `setup_script`, and `UPKEEP` goes up with them |
| A technical trade-off | write the ADR first (`docs/adr/NNNN-title.md`: Status / Context / Decision / Consequences) |
| Tests | `tests/unit.sh` (pure helpers), `tests/e2e.sh` (a real install on a throwaway Ubuntu 24.04 machine) |

## Hard rules

1. The registration token never reaches a file, a command line, a log or a process listing. `--token` stays refused.
   The report key (ADR-0007) reaches only `/etc/node-runner/report.key` (0600, root) and curl's standard input;
   `--report-key` stays refused.
2. Jobs never get root, capabilities, the machine's files, or a route to anything but the public internet (and the
   endpoints the owner allows). A change to the isolation changes `node-runner check` and `tests/e2e.sh` with it.
3. The repository is public: no real hostnames, internal URLs, tokens or people's names, in code, tests or docs.
   Examples use `example.com`, `OWNER/REPO` and the documentation address ranges.
4. Pure helpers (no I/O) live in the helper section and get unit tests; everything that touches the machine is
   covered by the end-to-end test. Never word-split a value a user typed (`nullglob` is on): read it into an array.
5. `RUNNER_VERSION` and both `RUNNER_SHA256` values change together, from GitHub's release page.
6. `UPKEEP` goes up whenever `setup_script` (or a script it writes) changes, so `upgrade` brings old containers along.
7. No Python, no other language: the script must run on a fresh Ubuntu with nothing installed.
8. Everything in the repository is English; only `README.<locale>.md` files are translations.

## Commands

- `mise run check`: shfmt, ShellCheck (warnings are errors), convention check
- `mise run test`: unit tests (any machine, no root)
- `mise run test:e2e`: installs node-runner on this machine and tests it end to end (root, Ubuntu 24.04; CI runs it
  on GitHub's ubuntu-24.04 runners for both package sets)

## Code style

Bash with `set -Eeuo pipefail`, formatted by `shfmt -i 2 -ci`. Associative array keys use `_`, never `-` (shfmt reads
`OPT[a-b]` as arithmetic). Test names describe behaviour. Commit subjects read `Area: summary` in the imperative,
and the body says what was checked. PR descriptions carry the acceptance record from
`.github/pull_request_template.md`.
