# node-runner

A self-hosted [GitHub Actions](https://docs.github.com/actions) runner for an Ubuntu 24.04 machine you do not want to
hand over. Jobs run in a container of their own, as an unprivileged user (one for each repository the machine
serves): they cannot become root, see none of the machine's files, and reach only the public internet, never the
machine itself, its local network or cloud metadata addresses. The machine's owner decides how many CPUs and how much memory jobs get, and can change it at any time.

It is one bash script. Read it before you run it as root: [`node-runner`](node-runner).

## Install

On Ubuntu 24.04 or later (x86_64 or arm64; a physical machine or a full virtual machine, not an LXC container):

```sh
curl -fsSLO https://github.com/un-canon/node-runner/releases/latest/download/node-runner
curl -fsSLO https://github.com/un-canon/node-runner/releases/latest/download/node-runner.sha256
sha256sum -c node-runner.sha256
sudo bash node-runner install --url https://github.com/OWNER/REPO --labels heavy,un-canon-node --cpus 8 --memory 16
```

The installer asks for anything you leave out, then for the **registration token** (input hidden). The token comes
from an admin of the repository: *Settings > Actions > Runners > New self-hosted runner* shows it in the
`./config.sh --url ... --token XXXXX` line, or `gh api -X POST repos/OWNER/REPO/actions/runners/registration-token
--jq .token` prints one. It is valid for one hour, is used once and is never stored ([ADR-0003](docs/adr/0003-registration-token.md)).

The first install takes a few minutes and shows how far it has got: it builds the container's Ubuntu from your
machine's own apt mirror and installs what CI jobs usually need (compilers, Java, Playwright's browser libraries and
fonts, NSIS and LLVM for Windows cross builds, WebKitGTK and the other libraries Tauri apps build against, Tesseract
OCR). Downloads try IPv4 first and give up on a stalled connection after a minute, retrying, so a network whose IPv6
path stalls does not stall the install. At the end it checks the isolation from inside the container and prints the
result. If it stops part way (a lost connection, Ctrl+C), it ends its downloads too; run the same command again and
it picks up where it stopped. Over SSH, running it inside `tmux` keeps it going when the connection drops.

Workflows then pick the runner by its labels:

```yaml
jobs:
  build:
    runs-on: [self-hosted, heavy]
```

## What jobs can and cannot do

| Jobs can | Jobs cannot |
| --- | --- |
| use the CPUs and memory the owner gave them (`nproc` shows the number) | become root (no sudo, no capabilities, setuid programs do not elevate) |
| reach the public internet over IPv4, with DNS, as on GitHub's hosted runners | see the machine's files or other users' processes |
| | read another repository's runner, checkouts or caches on the same machine |
| keep tool caches in their home between jobs | reach the machine's own services (loopback or its addresses) |
| build packages and installers | reach private, link-local (cloud metadata) or other reserved addresses |
| | run Docker (use GitHub's hosted runners for `services:` and container jobs) |

`sudo node-runner check` proves the right-hand column from inside the running container at any time. Jobs get IPv6
only on a machine without an IPv4 route, such as one behind NAT64.

## For the machine's owner

```sh
sudo node-runner status              # what it is doing, its limits, its runners and the jobs done
sudo node-runner set --cpus 6        # change the limits; more applies at once, to running jobs too
sudo node-runner set --memory 12     # less memory waits for a running job to finish (see below)
sudo node-runner set --disk 200      # a larger disk applies at once; a smaller one waits for a running job
sudo node-runner set --cancel        # call off a change that waits for a running job
sudo node-runner pause               # take no new jobs, also after a reboot (a running job finishes first)
sudo node-runner resume
sudo node-runner logs -f             # the runners' output
sudo node-runner shell               # a shell inside the container, as jobs run (--runner KEY: as that runner's)
sudo node-runner update              # install the latest release of node-runner, if it is newer
sudo node-runner set --report URL    # report this node's faults to a monitor (off by default, see below)
sudo node-runner uninstall           # remove the runner, the container and the service
```

**State.** `status` says `online, idle`, `running a job`, `starting`, `stopping`, `paused`, `restarting after a
failure`, or `stopped`: the node should run but does not; `sudo node-runner resume` starts it again, and
`sudo node-runner logs` shows why it stopped.

**CPUs.** `--cpus N` counts hardware threads, as `nproc` does. Whole cores are given first, starting from the
highest-numbered core, so jobs and your own programs share as few cores as possible: on a 16-core, 32-thread processor
`--cpus 8` is 4 whole cores. `--cores N` gives N whole cores with all their threads, and `--cpu-list 8-15,24-31`
names the CPUs exactly. **Memory** is a hard limit for everything jobs run, without swap.

**Disk.** The container has a disk of its own: 150 GB by default, or less where your disk cannot give that while
10 GB stay free (`--disk GB` chooses; `--disk none` installs without a cap). It is a sparse file, so it takes only
what the container holds, and space that jobs free goes back to your disk. A job that fills it gets "No space left on
device", and your disk keeps the rest. `status` shows how much is used. Nodes installed before 0.4.0 have no cap
until `set --disk GB` moves their files into a disk of their own (the runner stops while they are copied, after a
running job). Details: [ADR-0006](docs/adr/0006-disk-cap.md).

**Changes during a job.** Changes apply to the running container, without a restart, except those that would cut a
running job short: less memory (the job may already use more than the new limit, and would be killed), a new
proxy or allow list (the container restarts), and a smaller disk or a first cap (the container stops). Those wait for the running job: `set` returns at once, the runner
takes no new job, and once the job has finished the change is made and the runner takes jobs again. `--after-job`
makes any change wait like this, for example fewer CPUs. `status` shows a change that waits; `set --cancel` calls it
off, and the runner takes jobs again. `--now` makes a change at once all the same. A change that waits when the
machine shuts down is made when it starts again, before the runner.

**Restricted networks.** If GitHub is slow or blocked where the machine is, give the runner and its jobs an HTTP
proxy: `--proxy http://127.0.0.1:7890` (a proxy on the machine itself) or `--proxy http://192.168.1.10:7890` (one on
your network). Jobs can reach the proxy's port and nothing else on your network. Other private endpoints jobs need,
such as a package cache, are opened one by one with `--allow 192.168.1.20:3142`.

**Stopping it.** `pause`, or shut the machine down. GitHub sends no jobs to an offline runner; jobs that ask only for
its labels wait until it is back. The repository's admins can also delete the runner in the repository's settings,
which cuts it off at once.

Whenever node-runner stops the runners (`pause`, `upgrade`, `update`, `register`, `unregister`, `uninstall`), they
take no new job from that moment, and a running job finishes first and keeps its result; Ctrl+C while the command
waits leaves the node taking jobs. `--now` stops a running job at once instead: GitHub shows it failed ("The runner
has received a shutdown signal") and it can be re-run. So does shutting the machine down. In the rare case that a
runner takes a job at the very moment it stops, that job is stopped too, and the command says it needs a re-run.

## Updates

`sudo node-runner update` downloads the latest release and installs it if it is newer than the machine's, then
updates the container with it (`upgrade`). A running job finishes first, and a paused node stays paused. It changes
nothing when the machine already has the latest release, and never installs an older one. While a change waits for
a running job, the automatic update waits for its next look.

`sudo node-runner set --auto-update on` (or `install ... --auto-update on`) makes the machine do this by itself once
a day, at a random time in the first hours after midnight, catching up after it was switched off;
`set --auto-update off` stops it. It is off unless the owner turns it on, because of what it means: whoever can
change this repository's `main` can then run code as root on the machine, without the owner looking first (a change
that raises the version is published as a release by itself once CI has passed). The download must match the
checksum published with it, which catches a damaged download but not a bad release. Turn it on only if you trust
this repository's maintainers as much as the script you installed ([ADR-0004](docs/adr/0004-automatic-updates.md)).

The version before an update stays as `/usr/local/sbin/node-runner.previous`. To go back to it:

```sh
sudo node-runner set --auto-update off
sudo node-runner.previous upgrade
```

## Reports to a monitor (off by default)

A node can report its state and its faults to a monitor site, so that the people who use it see why a runner takes
no jobs. Nothing is sent unless the owner turns it on:

```sh
sudo node-runner set --report https://monitor.example.com/api/nodes/report --report-id CLIENT_ID
sudo node-runner set --report off    # stop, and delete the key
```

The monitor's admin gives you the address and a key for this machine. Behind Cloudflare Access the key is a service
token's Client Secret and `--report-id` its Client ID; without `--report-id` the key goes as a bearer token.
`set --report` asks for the key without showing it (`--report-key-stdin` reads it from standard input instead), sends
a first report, and turns reports on only if the monitor accepts it; otherwise nothing changes. The key is kept in
`/etc/node-runner/report.key`, readable by root only. It never goes on a command line, into a log or into the
container, so jobs cannot read it. `status` shows where reports go, the monitor's last answer and the faults found.

When the monitor refuses a report, `set --report`, `status` and the journal (`journalctl -u node-runner-report`) say
how, for which runner name, and what to do. A monitor that links each key to runner names can name its reason:

| The monitor answers | What to do |
| --- | --- |
| `403`, `not_linked` | no one has linked the key yet: on the monitor, link the key's Client ID to this runner name, then run `set --report` again |
| `403`, `wrong_name` | the key is linked to other runner names: link it to this one as well |
| `403`, `report_only` | the key may only send reports: the address is not the monitor's report address |
| `401`, another `403`, or a sign-in page | the key (or the Client ID) is wrong, expired or revoked: set it again with `set --report` |
| `404` | check the address |

Every 30 s, and right after a change, the machine sends one report per runner name. A report holds only:

| Field | What it holds |
| --- | --- |
| `name` | the runner's name on GitHub |
| `phase` | `setting_up`, `online`, `paused`, `offline`, `draining`, `upgrading`, `updating` or `removing` |
| `working` | whether a job runs |
| `agent`, `client` | `node-runner` and its version |
| `cpus`, `memoryGb`, `diskGb` | the limits (`diskGb` is null without a cap) |
| `faults` | each fault below: its kind, level and cause, since when, how often, a value (the memory, the percentage, the clock's offset), the fix to suggest, and the job it hit (the job's name and the repository) |

No log lines, files, addresses or host name. The faults:

| Fault | Level | When |
| --- | --- | --- |
| memory | attention | a job ran out of memory; for a day, while it is among the newest five jobs, until the memory is raised above what it had |
| disk | attention, down | the container's disk is 85% full between jobs (95%: down); or this machine's disk has less than 10 GB free while the container's could still grow |
| network | down | the runner has not reached GitHub for a minute |
| service | down | the container has been stopped for two minutes, not by node-runner; or it restarted three times in ten minutes |
| registration | down | GitHub deleted the registration, or a runner is not configured |
| clock | attention, down | this machine's clock is a minute or more off the monitor's; down when GitHub refused the runner for its clock |
| outdated | attention | the container's setup is older than node-runner (`sudo node-runner upgrade`) |
| cut-off job | attention | node-runner stopped a running job in the last day (`--now`, or a job taken as a drain began) |

Details: [ADR-0007](docs/adr/0007-reports-to-a-monitor.md).

## For the repository's admin

- One machine can serve several repositories: `sudo node-runner register --url https://github.com/OWNER/OTHER
  --name NAME --labels heavy,un-canon-node` asks for that repository's token and adds a runner for it in the same
  container. Give it the name and labels of the first, so that it shows as the same machine. Each runner has a user
  of its own (`runner`, `runner2`, ...): a job cannot read another repository's runner, its GitHub credentials,
  checkouts or caches, nor see its processes. The node runs one job at a time, so that each job has the whole limit
  it sees in `nproc` and `/sys/fs/cgroup/memory.max`: a job that another repository's runner takes meanwhile waits in
  its step "Set up runner", and its log says so ("this node runs one job at a time"); `status` shows which job
  waits. What a job leaves in `/tmp`, `/var/tmp` or `/dev/shm` goes with it. Details:
  [ADR-0008](docs/adr/0008-a-user-per-runner-and-one-job-at-a-time.md). A node set up before 0.7.0 gives its runners
  their own users at `sudo node-runner upgrade` (each but the first starts with an empty home), and registers no
  further repository until then.
- GitHub adds the labels `self-hosted`, `Linux` and `X64` (or `ARM64`). node-runner adds `node-runner`, so that tools
  can tell its runners from others (runners registered before 0.3.0 get it when they register again); `--labels`
  adds yours. Labels added on GitHub's page stay on that registration only: a runner registered again gets just the
  ones `--labels` gives, so give them all.
- GitHub cannot rename a runner: register it again under the new name, with a new token and the same labels, then
  delete the old entry, which stays behind as offline: `sudo node-runner unregister KEY` (the key is the repository's
  path, such as `owner-repo`; `unregister` alone lists them; it waits for a running job), then
  `sudo node-runner register --url https://github.com/OWNER/REPO --labels heavy,un-canon-node --name NEW-NAME`.
- Removing access: delete the runner under *Settings > Actions > Runners*. `sudo node-runner unregister KEY` and
  `uninstall` clean up the machine.
- Jobs on this runner get `/sys/fs/cgroup/memory.max` and `cpu.max` with the owner's limits, to size test workers.

## How it works

`node-runner install` installs systemd-container, passt, nftables and debootstrap; builds an Ubuntu 24.04 tree in
`/var/lib/node-runner`; and runs it as the systemd service `node-runner` with systemd-nspawn: a user namespace
(the container's root is an unprivileged user on the machine), no init, a start script that keeps only the
capabilities it needs to start each runner as its own unprivileged user with none (ADR-0008), and a network
namespace of its own. The host loads nftables rules into that namespace
before connecting it to the network with pasta, a userspace network stack, so nothing on the machine's own
firewall or bridges changes and no port is opened. The CPU and memory limits are the service's `AllowedCPUs` and
`MemoryMax`; the disk is an ext4 filesystem in a sparse file, mounted where the container's files are. Details and the reasons: [ADR-0002](docs/adr/0002-container-per-node.md).

Files on the machine: `/usr/local/sbin/node-runner` (and `node-runner.previous` after an update),
`/etc/node-runner/` (settings; nothing secret but the report key `report.key`, while reports are on),
`/var/lib/node-runner/` (the container's disk `rootfs.img`, mounted on `rootfs`, with its caches and job history, and
what the reports remember in `report/`), `/etc/systemd/system/node-runner.service` and the disk's mount unit
`var-lib-node\x2drunner-rootfs.mount`, with automatic updates `node-runner-update.timer` and
`node-runner-update.service` beside it, with reports `node-runner-report.timer` and `node-runner-report.service`,
and while a change waits for a running job `node-runner-planned.service` and `/etc/node-runner/planned.conf`. How stopping and waiting changes work: [ADR-0005](docs/adr/0005-stop-without-cutting-a-job-short.md).

## Development

```sh
mise run check     # shfmt, ShellCheck, convention check
mise run test      # unit tests, no root needed
mise run test:e2e  # a real install on THIS machine (root, Ubuntu 24.04): use a throwaway VM
```

CI runs all three; the end-to-end test installs node-runner on GitHub's Ubuntu 24.04 runners with a stand-in for the
GitHub runner and checks an install that stops part way, isolation, limits, restarts, pause, a proxy, a second
registration with its own user and one job at a time, upgrade (also of a node whose runners shared a user), the disk, reports to a stand-in monitor with the faults they carry, updates from stand-in
releases and uninstall.

Releases: bump `VERSION` in the script and merge. Once CI has passed on that commit of `main`, the `release`
workflow tags it `vX.Y.Z` and publishes the release with `node-runner` and `node-runner.sha256`, which `update`
downloads. A release published on GitHub's page, or a pushed tag, gets the same two files.
Rules for contributors (people and agents): [AGENTS.md](AGENTS.md).

## License

[MIT](LICENSE)
