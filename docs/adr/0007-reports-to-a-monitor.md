# ADR-0007: Reports to a monitor, off by default, with a key that can only report

- Status: accepted

## Context

GitHub's list of runners says whether a runner is online and whether it is busy. It does not say why one fails: a
job killed for memory, a full disk, a runner that cannot reach GitHub, a deleted registration, a wrong clock. The
people who run the repositories keep a monitor site. It shows such faults for the machines that report them, and
they asked for marks on runners with a memory overrun, a network failure or another problem. A node-runner machine
reports nothing, so the monitor shows GitHub's state alone.

A node-runner machine belongs to someone else (ADR-0002). Anything that leaves it, beyond the runner's own traffic
to GitHub, is the owner's choice. Any credential kept on it must be worth no more than its one use, because whoever
reads it (the owner, a backup, an intruder) gets exactly that. Jobs must never see it.

The monitor sits behind Cloudflare Access. Members sign in through an identity provider; a machine cannot. A machine
can present a service token instead: two headers, `CF-Access-Client-Id` and `CF-Access-Client-Secret`. Access
checks them before the request reaches the site. A token can be limited to one path of the site, by an Access
application for that path, and it can be revoked at Access at any time.

## Decision

1. **Off unless the owner turns it on.**
   - `sudo node-runner set --report URL [--report-id ID]` asks for the report key at a hidden prompt.
     `--report-key-stdin` reads the key from standard input instead.
   - It sends a first report at once. Reporting turns on only if the monitor accepts that report; otherwise the
     command says how it was answered and changes nothing.
   - `set --report` changes nothing else; it refuses other `set` options beside it.
   - `set --report off` turns reporting off and deletes the key, and so does `uninstall`.
   - `status` says where reports go, when the last one went, and how it was answered.
   - There is no `--report-key` option: the installer refuses it, as it refuses `--token` (ADR-0003).
2. **The key.**
   - With `--report-id`, the monitor sits behind Cloudflare Access. The id is a service token's Client ID, which is
     not a secret and is kept in `node.conf`. The key is the token's Client Secret, and reports carry both headers.
   - Without `--report-id`, the key is sent as `Authorization: Bearer KEY`.
   - The monitor's admin issues one key per machine and revokes it at the monitor. With Access, the admin limits
     the token to the report path. The machine's owner types the key once.
   - The key must be printable ASCII without spaces, 16 to 1024 characters, and the id letters, digits, `.`, `_` and
     `-`. Both are checked before use, so neither can add a header line.
3. **Where the key is kept.**
   - In `/etc/node-runner/report.key`, mode 0600, owned by root. It is written to a temporary file in the same
     directory, which `mktemp` makes 0600, then renamed into place.
   - Never on a command line: curl reads the header lines from its standard input (`-H @-`, curl 7.55 and later;
     Ubuntu 24.04 has 8.5).
   - Never in a log, in the journal or in `status`.
   - Never in the container. The container has its own root and does not see `/etc/node-runner`, so jobs cannot read
     the key.
4. **What a report holds: flags and counters only, in the monitor's format.**
   - `name`: the runner's name as registered with GitHub.
   - `phase`: one of `setting_up` (install, register), `online`, `paused`, `offline`, `draining` (a drain, or a
     change that waits for the running job), `upgrading`, `updating` or `removing` (unregister, uninstall).
   - `working`: whether a job runs.
   - `agent` and `client`: `node-runner` and its version. The agent tells the monitor which fixes to suggest: a
     Linux machine has no Windows, WSL or sandbox to restart.
   - `cpus`, `memoryGb`, `diskGb`: the limits (`diskGb` is null without a cap).
   - `faults`: the faults found (item 6). Each has its kind, level, cause, the start of its spell, a count, a value
     where one fits (the memory a job had, the disk's percentage, the clock's offset), and the fix the monitor
     should suggest. `detail` is always null. A fault that hit a job names it: the job's name as the runner logs it
     (`Running job: NAME`) and the repository of its registration. With several registrations, the repository is
     the one whose runner was busy; it is empty when that cannot be told.

   A report holds none of the runners' own words, and no file paths, addresses, host name or token, and nothing
   about the machine beyond the limits. A machine whose runners are registered under several names sends one report per name. Several
   registrations under one name send one report.
5. **How it is sent.**
   - A timer on the machine (`node-runner-report.timer`) runs `node-runner _report` as root every 30 s, and once
     after boot. It runs on the machine's own network, never in the container.
   - Each run sends one HTTPS POST per name, with `--proto =https`, at most 10 s, no redirects followed, and through
     `--proxy` when the node has one.
   - One more report goes right after a change worth showing: `register`, `unregister`, `pause`, `resume`, `set`,
     a drain, `upgrade`, and a planned change made.
   - A failed report is not retried before the next run.
   - The report service has no start limit (`StartLimitIntervalSec=0`): with systemd's default, a burst of changes
     would make it refuse reports for a while and mark the unit failed. Each run is short, and nothing restarts it.
   - Nothing in the answer is acted on. The answer's `Team-Time` header (the monitor's clock) is read for the clock
     check (item 6). Remote changes of the limits, if they come, need a switch of their own and an ADR of their own.
   - A refusal can name its reason in a JSON body, as `{"error":"not_linked"}`. node-runner reads at most 64 KiB of
     the answer into a file only root can read, looks for the code in its first 4 KiB, and deletes the file. It
     keeps the code only when it is a plain word (letters, digits, `.`, `_`, `-`; at most 64), so the monitor's own
     text is never printed. `set --report`, `status` and the journal show the code, the runner name the refused
     report was for, and what to do. The codes it knows are a monitor's that links each key to runner names:
     `not_linked` (no one has linked the key yet), `wrong_name` (the key is linked, but not to this runner name)
     and `report_only` (the key may only send reports, and the address is another path). For a sign-in page (a
     redirect), 401 or another 403 it says to set the key again; for 404, to check the address.
6. **The faults node-runner finds.**
   - The kinds, levels and thresholds are those of the monitor's other nodes. Each fault's time is when its spell
     began. What the runs remember (the spells, journal cursors, recent kills and cut-off jobs) is kept in
     `/var/lib/node-runner/report/` (root only). A spell starts anew after more than five minutes without a run.
   - The facts come from what the machine keeps itself: systemd's state of the container, the container service's
     journal (the runners' output), the kernel's log, the container's cgroup, and the disks' free space. A run
     reads none of the container's files, which a job could point anywhere. The first run after reporting is
     turned on reads the last ten minutes of the journals, so a fault from just before shows.
   - Times go out in the monitor's clock: the machine's, less the offset that the last answer's `Team-Time` showed.
   - **memory**, attention: the kernel's log (`journalctl -k`) shows a kill for memory in the container's cgroup,
     and when; the container's `memory.events` counter catches a kill the log missed. The runners' lines in the
     service's journal (`Running job: NAME`, `Job NAME completed`) say which job ran then. A job counts once
     however often it ran out. The fault stays while a job it hit is among the newest five, for a day at most, and
     until the memory is raised above what that job had.
   - **disk**, attention at 85% of the container's disk between jobs, and down at 95% (the cap's image, or without
     a cap the machine's disk the container lives on). Also attention when the filesystem under the sparse image
     has less than 10 GB free and the image could still grow past that (ADR-0006).
   - **network**, down: for a minute or more the runner has said that it cannot reach GitHub
     (`Runner connect error`) while the container runs.
   - **service**, down: the container has been stopped for two minutes while it is enabled and nothing of
     node-runner's stopped it, or systemd has restarted it three times in ten minutes.
   - **registration**, down: the runner says GitHub deleted its registration, or that it is not configured.
   - **clock**, down when GitHub refused the runner for its clock. Attention when the machine's clock is a minute or
     more off the monitor's (the container shares the machine's clock).
   - **outdated**, attention: the container's setup is older than node-runner (`node-runner upgrade` is due).
   - **cut-off job**, attention, for a day: node-runner stopped a running job, through `--now` (cause `now`) or
     because a job slipped in during a drain (cause `drain`). The fault counts them and names the latest.
   - `status` lists the faults of the last report, as the monitor shows them.

## Consequences

- The monitor shows the faults of node-runner machines beside those of its other nodes. A machine that does not
  report still shows GitHub's state alone.
- The owner sees in `status` that the machine reports, and where to. The README lists every field.
- A leaked key lets its holder send false reports for that machine, and nothing else. It cannot register runners,
  reach GitHub, or reach the rest of the site, because Access limits the token to the report path. The admin
  revokes the key at the monitor.
- An expired or revoked key shows in `status` as a refused report. The monitor then shows that machine's last report
  as old, and after a day it shows GitHub's state alone. A new key is set with `set --report` again.
- Cloudflare Access answers a service token it does not accept with 401 or 403, or, where the team has not turned on
  strict service token authentication, with a redirect to its sign-in page. curl does not follow it, so the key goes
  nowhere else, and the redirect shows as a refusal.
- When a machine has several runner names and the monitor refuses some of them, `status` shows the first refusal.
- Each runner name costs one small HTTPS request every 30 s.
- Faults are judged only while reporting is on, because the judging is part of `_report`.
- A job can write lines that look like the runner's to the container's output, which is the journal the runs read.
  It could so make the reports show a fault that is not there, clear one, or name another job. It cannot read the
  key, reach the monitor as this machine, or change what the monitor shows of other machines. Jobs come from the
  repositories the node serves, whose people the owner already lets run code here (ADR-0002).
- The end-to-end test reports to a local HTTPS listener. It checks every field and each fault it can bring about
  (memory, disk, network, registration, clock, outdated, cut-off job), the phases, refused reports with and without
  a reason, and that the
  key appears in no file but `report.key`, in no journal line, and in no process's arguments or environment.
