# Lessons

Mistakes and surprises worth not repeating. Each entry: a one-sentence rule, why, the evidence, and how often it
was seen (distinct days). A lesson seen on three days becomes a rule in AGENTS.md.

## systemd and systemd-nspawn

**With `--private-users`, let nspawn create the network namespace (`--private-network`) and attach to it from the
host; do not pass `--network-namespace-path`.** systemd 255 joins the given namespace after creating the user
namespace, and the join fails with EPERM.
- 2026-12-22: "Failed to join network namespace: Operation not permitted"; nspawn.c (v255) joins it in the inner
  child. Seen 1×.

**In a container without init, set `--kill-signal=SIGRTMIN+3`.** Outside boot mode the default is no signal: SIGTERM
to nspawn ends the container at once, and the runners never get to finish. With `--as-pid2` the stub forwards
SIGRTMIN+3 as SIGTERM then SIGHUP to the payload, so the payload traps both.
- 2026-12-22: read in nspawn.c and stub-pid1.c (v255). Seen 1×.

**nspawn mounts a tmpfs on `/tmp` sized at 10% of memory unless `SYSTEMD_NSPAWN_TMPFS_TMP=0`.** CI jobs write
gigabytes to `/tmp`; GitHub's runners keep it on disk.
- 2026-12-22. Seen 1×.

**A minbase debootstrap has no time zone data: use `--timezone=off`.**
- 2026-12-22: "Failed to mount /etc/localtime". Seen 1×.

**A oneshot service that commands start after each change needs `StartLimitIntervalSec=0`.** systemd refuses a
sixth start within 10 s ("start-limit-hit"), marks the unit failed and drops that run.
- 2026-12-22: the end-to-end test of reports, which starts the report service about once a second while it waits,
  failed on CI (run 51063901002, ci package set) at "the journal says so once": both starts meant to bring a
  refusal were refused by systemd instead (the base set passed). Seen 1×.

**A unit must not reload systemd after removing its own unit file while it still runs.** The reload loads it as
not-found, with systemd's default start timeout (90 s) in place of its own, counted from when its start began: a
oneshot that has run longer than that is killed at once.
- 2026-12-22: the planned service made a disk change after waiting two minutes for a job, removed its unit, reloaded,
  and was killed in the same second ("start operation timed out"), before it started the runner; read in
  `service_coldplug_timeout` and `service_load` (service.c, v255). Seen 1×.

**A service that traps SIGTERM to stop must exit 0 (or list its status in `SuccessExitStatus=`).** systemd counts
`exit 143` as a failure, unlike death by the signal itself, and lists the unit as failed until `reset-failed`, also
once its file is gone.
- 2026-12-22: the end-to-end journal showed "Failed with result 'exit-code'" for the planned service after each
  `set --cancel`; the machine stayed "degraded". Seen 1×.

**Test a wait at the length real use gives it.** The end-to-end test's planned changes waited about ten seconds for
their job; real jobs run for minutes, past systemd's 90 s defaults, and only real use found the timeout above.
- 2026-12-22: the first planned change on the first owner's node left it stopped; the test now runs a job longer
  than 90 s while a change waits. Seen 1×.

**A capability list in nspawn is computed as `(default | plus | NET_ADMIN with --private-network) & ~minus`: to
keep a few, drop the others one by one.** `--drop-capability=all` wins over everything, and the payload as uid 0 also
gets the kept capabilities as inheritable ones, which a child keeps unless it clears them (`setpriv --inh-caps=-all`).
- 2026-12-22: read in nspawn.c (v255) for the start script of ADR-0008; `check` compares its capabilities with the
  four it keeps (`00000000000001e0`). Seen 1×.

**Never run a program of the container as the machine's root: run the machine's own in the container's namespace
(`mount -N`, `nsenter --net`).** `nsenter --mount` takes the container's root directory with it, so the `mount` it
ran was the container's: set-uid to the container's root, which the idmapped root file system shows the machine as
an unprivileged id, it ran without root's rights. Not set-uid, it would have been a file the container's root can
change, run as the machine's root.
- 2026-12-22: 0.7.0's second CI run: the start stopped at the hidepid remount with "must be superuser to use
  mount" (libmount's words for EPERM when the effective uid is not 0). Reproduced locally with a set-uid `mount` of
  uid 100000 bound over `/usr/bin/mount` in a namespace; the machine's `mount -N` works there. Seen 1×.

**A remount sets the mount's flags anew: name those to keep.** `mount -o remount,hidepid=invisible /proc` in the
container's namespace dropped nspawn's `nosuid,nodev,noexec`; the remount now names them, and `check` makes sure.
- 2026-12-22: seen in the same local reproduction. Seen 1×.

## pasta

**Always pass `-t none -u none -T none -U none` (or the one port meant).** pasta's defaults (`auto`) forward every
port listening on the host's loopback into the namespace, and the other way round.
- 2026-12-22: found in the man page while designing the egress rules; the e2e test now checks that a port on the
  machine's loopback is out of reach. Seen 1×.

**As root, pasta drops to `nobody` before it joins the namespace unless `--runas 0:0`.**
- 2026-12-22: "Couldn't switch to pasta namespaces: Operation not permitted". Seen 1×.

**pasta cannot open `/proc/PID/ns/net` of the container: bind-mount it to a file and pass that.** Opening a
`/proc/PID/ns/*` link needs the right to ptrace PID; pasta drops CAP_SYS_PTRACE before it opens the namespace, and
the container's init runs under another uid. `ip netns attach` works the same way.
- 2026-12-22: the first real start on GitHub's runner failed with "Couldn't open network namespace /proc/…/ns/net:
  Permission denied", although `nsenter` (still holding every capability) had just loaded the rules there; the
  local tests had used an `ip netns` file. Reproduced locally, then fixed with a bind mount at
  `/run/node-runner/netns` that `ExecStopPost` removes. Seen 1×.

**The unit's device policy also binds `ExecStartPost` and what it starts: allow `/dev/net/tun` for pasta.**
`DevicePolicy=closed` is enforced on the whole unit's cgroup, control processes included.
- 2026-12-22: the fourth CI run: "Failed to set up tap device in namespace" (the local test had no device policy).
  systemd's own `systemd-nspawn@.service` has `DeviceAllow=/dev/net/tun rwm`. Seen 1×.

**Run the end-to-end test before calling the installer done.** Each of the first four CI runs found a bug no unit
test could (an apt mirror list, a shadowed variable, the namespace and the device policy above).
- 2026-12-22. 0.7.0's first two CI runs found two more: the runner archive's owner, and the hidepid remount above.
  Seen 1×.

## Bash

**Run a container-side script on a development machine only with every directory it deletes in made private.** The
user helpers' `find /tmp ... -uid N -exec rm -rf` ran in a namespace that had only `/etc` and `/home` of its own.
- 2026-12-22: it deleted the development machine's files of uid 1001 and 1002 in `/tmp` (unpacked tools whose
  archive kept its owner, ShellCheck and actionlint among them). Seen 1×.

**Try an option of a tool with the one the container has.** Ubuntu 24.04's findutils 4.9 has no birth time
(`-newerB`); the `find` of the development machine's shell, another implementation, had it.
- 2026-12-22: the job-completed hook's first clean-up of `/tmp` by birth time found nothing in the container's `find`;
  it now compares with a list of inodes the job-started hook makes. Seen 1×.

**A function that fills its caller's variable by name (`printf -v "$1"`) must not have a local of a name callers
use: the value lands in the local.** Prefix such locals with `__`.
- 2026-12-22: `read_token token …` declared `local token`, so install's `token` stayed unset ("token: unbound
  variable" after registration was reached); `ask answer …` had the same bug, so typing "yes" never confirmed
  uninstall. Unit tests now call both from a caller with those names. Seen 1×.


**Never source `/etc/os-release` in this script: its `VERSION` collides with ours, which is read-only.** Read single
fields with `os_release KEY`.
- 2026-12-22: `preflight` failed with "VERSION: readonly variable"; found by ShellCheck's SC2031 note. Seen 1×.

**Never word-split a value someone typed: with `nullglob`, `[fd00::5]:3142` is a file pattern and vanishes.**
- 2026-12-22: IPv6 `--allow` entries silently produced no nftables rule; caught by the unit test that counts the
  generated rules. Seen 1×.

**Associative array keys use `_`: shfmt rewrites `OPT[cpu-list]` to `OPT[cpu - list]`, an arithmetic subscript.**
A key that must hold `-` (a runner's instance name) is quoted, `["example-one"]`. A test file that fills an array
the script declares declares it again (`declare -A OPT F`), or ShellCheck 0.11 takes its keys for variables (SC2154).
- 2026-12-22: every `--token-stdin` and `--cpu-list` lookup read an empty value after formatting; later the same day
  shfmt rewrote `REPO_OF=([example-one]=…)` in the report tests, and ShellCheck 0.11 (CI's; 0.9 said nothing) read
  `F=([phase]=…)` as arithmetic. Seen 1×.

**Feed a function that keeps state with `func < <(cmd)`, never `cmd | func`: a pipeline runs it in a subshell, and
what it sets is lost.**
- 2026-12-22: the first unit tests of the report's judge piped the events in and found no faults, though the events
  were right; `cmd_report` already used process substitution. Seen 1×.

**Tab is whitespace to `read`: with `IFS=$'\t'`, empty fields between tabs merge and the fields after them shift.**
Lines with empty fields use a separator that is not whitespace (the report's state files use US, `\x1f`).
- 2026-12-22: found while writing the report's state files, whose value, fix and job fields are often empty.
  Seen 1×.

**A background job of a non-interactive shell ignores SIGINT: stop it with SIGTERM.** bash sets SIGINT and SIGQUIT to
ignored for asynchronous commands when job control is off, so the runners the start script starts would never see
an interrupt.
- 2026-12-22: found while choosing the signal for the drain. Seen 1×.

**`wait -n -p VAR` interrupted by a trapped signal returns with VAR unset: test it before use under `set -u`.**
- 2026-12-22: "ended: unbound variable" in the first local run of the drain's start script. Seen 1×.

**Under `pipefail`, never end a check with `| grep -q`: grep exits at the first match, the writer gets SIGPIPE, and
the pipeline fails (141) although the text was there.** Match the captured output instead
(`[[ $(cmd) == *text* ]]`), or let grep read the whole input.
- 2026-12-22: the end-to-end test's `running_job` (`node-runner status | grep -q`) timed out on "a job is running"
  on CI (commit 6c2562a), though status said so. Seen 1×.

**On ext4, a `fallocate` that fails with "No space left on device" keeps what it allocated: the disk stays full until
the file is deleted.** A check that fills a disk with `fallocate` deletes the file whatever the result.
- 2026-12-22: found while writing the disk-cap checks (a 4 GB test filesystem showed 0 bytes free after a failed
  9 GB fallocate). Seen 1×.

**`nsenter` does not move a process into the target's cgroup.** A probe entered with nsenter alone saw the
machine's CPUs, not the container's; write its PID to the container's `cgroup.procs` first.
- 2026-12-22. Seen 1×.

## The GitHub runner

**Keep `no_proxy` simple (`localhost,127.0.0.1,::1`).** The runner's `config.sh` crashed with an
`ArgumentNullException` in `RunnerWebProxy` on a long `no_proxy` list with CIDR entries.
- 2026-12-22. Seen 1×.

**`config.sh` takes the token from `ACTIONS_RUNNER_INPUT_TOKEN`.** That keeps it off the command line.
- 2026-12-22: verified with a fake token, which reached GitHub's API (404). Seen 1×.

**Waiting until a runner is idle never ends on a busy repository: stop it from taking jobs first, then wait for the
running one.** A runner takes the next queued job as soon as its worker exits.
- 2026-12-22: `unregister` on the first owner's machine waited through two jobs, until the person used `--now`.
  Seen 1×.

**Send stop signals to `Runner.Listener`, not to `run.sh`.** `run.sh` forwards none; the listener was killed at the
service's stop timeout, GitHub kept its job "in progress" until the lease ran out (about 10 minutes), and deleting
the runner failed meanwhile ("Sorry, there was a problem deleting your runner").
- 2026-12-22: the rename on the first owner's machine; `run.sh` and `run-helper.sh` read in the runner's source.
  Seen 1×.

**Unpack the runner's archive with `tar --no-same-owner`.** Its files belong to "runner" in the archive, and tar run
as root gives them to whoever has that name: the new directory belonged to uid 1001 before its registration had made
its user.
- 2026-12-22: the first version of 0.7.0 failed every first registration on CI ("uid 1001 belongs to a runner
  already", e2e base, run 51188974539); GitHub's 2.339.1 archive lists `runner/runner` for every file. Seen 1×.

**Do not drain a runner with `run.sh --once`.** Its maintainers call it racy: a job can be handed to a runner that is
exiting, and fails about 10 minutes later as lost.
- 2026-12-22: actions/runner#510 and #4703; in Runner.cs a `--once` runner skips further job messages without
  acknowledging them. Seen 1×.

**A listener stopped between the worker's `Job result after all job steps finish` and its report leaves the job's
result as it is and gets no new job.** The worker reports the result itself; the listener's last status was Busy.
- 2026-12-22: read in JobRunner.cs, JobDispatcher.cs and BrokerMessageListener.cs (v2.339.1); the drain (ADR-0005)
  relies on it. Not yet seen on a real runner. Seen 1×.

**A job hook's background process must drop `RUNNER_TRACKING_ID` and every stream of the hook.** After the
job-completed hook the worker ends every process that carries the job's `RUNNER_TRACKING_ID`; a hook that exits while
a child keeps its stdout or stderr open is waited for 5 seconds and then killed with its process tree.
- 2026-12-22: read in JobExtension.cs and ProcessInvoker.cs (v2.339.1) for the one-job lock of ADR-0008, whose holder
  must outlive the hook; a stand-in worker in the end-to-end test now does the same clean-up. Seen 1×.

**A process that waits for another by polling `/proc` must count a zombie as gone.** An exited worker stays in
`/proc` (state Z) until its parent reaps it.
- 2026-12-22: the one-job lock was released 1 to 2 seconds after the first job's worker had exited; with state Z
  counted as gone, the next job started 23 ms after it. Seen 1×.

## Installing and updating

**Every long command must leave a state that the same command can pick up again.** The first real install stopped
at the start of debootstrap (its SSH window was closed, see below), and running it again was refused as
"already installed", although no runner existed; `status` called the half-installed node "paused".
- 2026-12-22: seen on the first owner's machine; `install` now continues when no runner is registered, `status` says
  "not set up", and an update whose container setup did not finish runs again the next time. Seen 1×.

**A long child process must end with the command that started it: run it in the background, `wait` for it, and on
HUP, INT and TERM end its whole process tree.** bash runs a trap only between commands and during `wait`, and wget
survives SIGHUP on purpose (it moves its output to `wget-log` and goes on).
- 2026-12-22: a closed SSH window ended the first owner's install; debootstrap and its wget went on as orphans, and
  the second install built into the same directory at the same time. Seen 1×.

**errexit holds inside a trap too: a `wait` for the process the trap has just killed returns 128+signal and ends the
script there.** Write `wait "$pid" || true` in a trap.
- 2026-12-22: the first version of the install's trap exited with 143, without its message and without removing its
  temporary file; found by interrupting a real debootstrap against a mirror that never answers, before committing.
  Seen 1×.

**wget does not fall back from a stalled IPv6 connection to IPv4, as curl and apt do: give debootstrap a wgetrc that
prefers IPv4 and times out.** A speed test with curl looks fine on such a network, because curl tries both.
- 2026-12-22: on the first owner's machine each of debootstrap's downloads waited about 100 s over IPv6, while curl
  measured 54 MB/s from the same mirror; `inet4_only = on` in the machine's `/etc/wgetrc` made the install fast.
  Seen 1×.

**A progress line is live only if every program between the status and the screen passes each line on at once: test
it with a stand-in that waits between lines.** mawk, Ubuntu's awk and the only one a minimal system has, reads a pipe
in blocks and holds its lines until the block fills or the pipe ends, `fflush()` or not; the end-to-end test only
checked that the lines were there.
- 2026-12-22: on CI (run 51156795422, ci package set, a slow mirror) "81 packages to download" was followed three
  minutes later by all ten of its progress lines in the same second, and the next 386 MB showed no line in 32
  minutes, until the job's timeout; mawk 1.3.4 20240123 printed five lines written a second apart all at the end.
  The status lines are now read by bash. Seen 1×.

**A command that ends with "start the node" must keep a paused node paused.** `upgrade` enabled and started the
service whenever a runner was registered, so it undid `pause`; an automatic update would have done so unattended.
- 2026-12-22: found while adding automatic updates. Seen 1×.
