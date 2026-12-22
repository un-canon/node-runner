# ADR-0002: Jobs run in a user-namespaced systemd-nspawn container with its own network

- Status: accepted

## Context

A repository wants a self-hosted GitHub Actions runner on a machine that belongs to someone else. The machine runs
Ubuntu 24.04 and its owner keeps using it. Whoever can push a workflow to the repository can run code on the runner,
so the owner needs guarantees that do not depend on trusting every contributor:

1. Jobs never become root and never see the machine's files.
2. Jobs reach the public internet only: not the machine itself (its loopback services, its other addresses), not its
   local network, not cloud metadata endpoints.
3. The owner decides how many CPUs and how much memory jobs get, and can change that later.
4. Installing and removing it is one command each, and removal leaves nothing running.

Jobs still need what GitHub's own Ubuntu image offers and cannot be installed without root: compilers, Java,
Chromium's libraries and fonts for Playwright, NSIS and LLVM for cross-built Windows installers.

### Options considered

- **A hardened systemd service on the machine itself** (DynamicUser, ProtectSystem, per-user nftables rules). The CI
  packages would land on the owner's system, the runner would see the machine's file tree (read-only at best), and
  every protection is a long list of unit settings that a single gap undoes.
- **Docker or Podman.** Neither is installed by default; Docker's group is root-equivalent, and its networking
  changes the machine's firewall. Rootless Podman would work but adds a stack the owner did not ask for.
- **A virtual machine** (KVM). The strongest boundary, but it needs hardware virtualization (often absent in rented
  or nested machines), an image pipeline, and a fixed memory reservation the owner loses even when no job runs.
- **systemd-nspawn with a user namespace.** In Ubuntu's archive (systemd-container), no daemon, managed by systemd
  like any service, so CPU and memory limits are ordinary unit properties.

## Decision

Each machine gets one container, `/var/lib/node-runner/rootfs`, an Ubuntu 24.04 (noble) tree built with debootstrap
from the machine's own apt mirror, run by `node-runner.service` with systemd-nspawn:

- **Building it.** debootstrap downloads with wget, which, unlike curl and apt, does not fall back to IPv4 when an
  IPv6 connection stalls, and by default waits 15 minutes for a silent server. node-runner hands it a wgetrc
  (`WGETRC`) that prefers IPv4, gives up on a connection after 20 s or a silent transfer after 60 s, and tries 5
  times. debootstrap runs in the background while the installer waits for it, so that an install that is stopped
  (Ctrl+C, or SIGHUP from a closed SSH session) ends debootstrap and every process it started; the next install
  builds the tree again from the start. Inside the container, apt reports its progress, which the installer prints
  in steps of 20%.

- **Who jobs are.** `--private-users=pick` maps the container to an unused range of 65536 user ids on the machine,
  with id-mapped ownership so the tree on disk stays owned by 0-65535 and needs no recursive chown. No init runs
  inside (`--as-pid2`: nspawn's stub reaps processes); the runners run as `runner` (uid 1001 inside), with
  `--no-new-privileges`, every capability dropped, and no sudo in the container. Root inside the container is used
  only by `node-runner` itself, in separate short-lived containers for setup and registration.
- **What jobs see.** Only the container's tree. Nothing of the machine is bind-mounted except a read-only
  `resolv.conf`. `/tmp` lives on disk, like on GitHub's runners (`SYSTEMD_NSPAWN_TMPFS_TMP=0`), and is emptied when
  the container starts.
- **Where jobs connect.** `--private-network` gives the container its own network namespace with only loopback.
  After the container starts, `node-runner _attach` (ExecStartPost) first loads nftables rules into that namespace
  and only then connects it with pasta, which copies the machine's address and routes and carries traffic through
  ordinary sockets on the machine, so nothing on the machine's own firewall, bridges or forwarding changes. pasta
  runs with `-t none -u none -T none -U none` (no port forwarded in either direction) and `--no-map-gw` (the gateway
  address is not the machine), and answers DNS on 169.254.1.1 with the machine's resolver. The rules accept
  loopback, DNS to 169.254.1.1, and the endpoints the owner allows (`--allow`, a proxy on the local network); they
  reject private, shared, link-local, loopback, documentation, benchmark, multicast and reserved ranges, and the
  machine's own addresses, so a blocked connection fails at once. Inbound, only replies are accepted. A proxy on the
  machine's loopback is the one exception: pasta forwards just that port (`-T PORT`). When the machine has an IPv4
  default route, pasta runs with `--ipv4-only`, so jobs get IPv4 only, as on GitHub's hosted runners: a network
  whose IPv6 path stalls would otherwise stall every tool in a job that does not fall back the way curl does (seen
  on the first owner's machine: about 100 s per download over IPv6, full speed over IPv4), and GitHub itself is
  reached over IPv4. A machine without an IPv4 route, such as one behind NAT64, keeps IPv6.
- **What jobs may use.** `AllowedCPUs=` (a cpuset, so `nproc` in a job shows the owner's number) and `MemoryMax=`
  with `MemorySwapMax=0`. `--cpus N` takes whole cores first, from the highest-numbered core down, so the machine's
  own programs and jobs share as few cores as possible; `--cores N` and `--cpu-list` say it exactly. `node-runner set`
  applies new limits to the running container (`systemctl set-property --runtime`) and writes them to the unit for
  the next start. Less memory waits until a running job has finished (unless `--now`; ADR-0005): without swap, a job
  that already uses more than the new limit is killed by the kernel. More memory and CPU changes apply at once; a
  running job keeps the worker count it chose at its start. A copy is written to the container's own cgroup (`memory.max`,
  `cpu.max`), where jobs can read it to size their test workers; it is written before the network comes up, so the
  first job after a start, which the runners take as soon as they connect, reads it too.
- **Restarts.** A runner that exits with an error restarts the container (Restart=on-failure), once the other runners
  have finished their jobs; one that GitHub removed stays stopped. Stopping the service stops the runners' listeners
  (`--kill-signal=SIGRTMIN+3`: the stub sends SIGTERM, then SIGHUP, and the start script passes SIGTERM to each
  `Runner.Listener`). The commands that stop the runners first stop them from taking jobs and let a running job
  finish, unless `--now` is given (ADR-0005).
- **Job hooks.** Before and after each job, hooks record the job's CPU time and the installers it built in
  `_history/jobs.jsonl` and empty its checkout; `status` summarises them.

## Consequences

- The kernel is shared with the machine. A kernel bug that escapes a user namespace would reach the machine as an
  unprivileged user id, not as root; owners who want a hypervisor boundary run node-runner inside a virtual machine.
- Jobs cannot run Docker (no daemon, no privileges): workflows with `services:` or `container:` jobs need GitHub's
  hosted runners.
- The container is Ubuntu 24.04 whatever the machine runs, so jobs see the same system on every node.
- `node-runner check` proves the guarantees from inside the running container, as the runner user: it is run by
  `install`, by the end-to-end test after every change of state, and by owners whenever they like.
- Two quirks shape the design and are recorded in LESSONS.md: systemd 255's nspawn joins a network namespace given
  with `--network-namespace-path` only after creating the user namespace, which fails with `--private-users`; and
  pasta's defaults forward every port of the machine's loopback into the namespace.

## Amendment (0.7.0): a user per runner

The container's payload is no longer the runner user with every capability dropped. Since upkeep 5 it is a start
script that runs as root inside the container's user namespace (still an unprivileged id range on the machine) with
CAP_SETUID, CAP_SETGID, CAP_SETPCAP and CAP_KILL and no new privileges, and starts each runner as a user of its own
with no capability, an empty bounding set and no new privileges; the container's `/proc` hides other users'
processes. Jobs still never get root or a capability. Reasons and details: [ADR-0008](0008-a-user-per-runner-and-one-job-at-a-time.md).
