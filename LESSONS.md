# Lessons

Mistakes and surprises worth not repeating. Each entry: a one-sentence rule, why, the evidence, and how often it
was seen (distinct days). A lesson seen on three days becomes a rule in AGENTS.md.

## systemd-nspawn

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
- 2026-12-22. Seen 1×.

## Bash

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
- 2026-12-22: every `--token-stdin` and `--cpu-list` lookup read an empty value after formatting. Seen 1×.

**`nsenter` does not move a process into the target's cgroup.** A probe entered with nsenter alone saw the
machine's CPUs, not the container's; write its PID to the container's `cgroup.procs` first.
- 2026-12-22. Seen 1×.

## The GitHub runner

**Keep `no_proxy` simple (`localhost,127.0.0.1,::1`).** The runner's `config.sh` crashed with an
`ArgumentNullException` in `RunnerWebProxy` on a long `no_proxy` list with CIDR entries.
- 2026-12-22. Seen 1×.

**`config.sh` takes the token from `ACTIONS_RUNNER_INPUT_TOKEN`.** That keeps it off the command line.
- 2026-12-22: verified with a fake token, which reached GitHub's API (404). Seen 1×.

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

**A command that ends with "start the node" must keep a paused node paused.** `upgrade` enabled and started the
service whenever a runner was registered, so it undid `pause`; an automatic update would have done so unattended.
- 2026-12-22: found while adding automatic updates. Seen 1×.
