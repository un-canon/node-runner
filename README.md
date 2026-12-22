# node-runner

A self-hosted [GitHub Actions](https://docs.github.com/actions) runner for an Ubuntu 24.04 machine you do not want to
hand over. Jobs run in a container of their own, as an unprivileged user: they cannot become root, see none of the
machine's files, and reach only the public internet, never the machine itself, its local network or cloud metadata
addresses. The machine's owner decides how many CPUs and how much memory jobs get, and can change it at any time.

It is one bash script. Read it before you run it as root: [`node-runner`](node-runner).

## Install

On Ubuntu 24.04 or later (x86_64 or arm64; a physical machine or a full virtual machine, not an LXC container):

```sh
curl -fsSLO https://github.com/un-canon/node-runner/releases/latest/download/node-runner
curl -fsSLO https://github.com/un-canon/node-runner/releases/latest/download/node-runner.sha256
sha256sum -c node-runner.sha256
sudo bash node-runner install --url https://github.com/OWNER/REPO --labels heavy --cpus 8 --memory 16
```

The installer asks for anything you leave out, then for the **registration token** (input hidden). The token comes
from an admin of the repository: *Settings > Actions > Runners > New self-hosted runner* shows it in the
`./config.sh --url ... --token XXXXX` line, or `gh api -X POST repos/OWNER/REPO/actions/runners/registration-token
--jq .token` prints one. It is valid for one hour, is used once and is never stored ([ADR-0003](docs/adr/0003-registration-token.md)).

The first install takes a few minutes and shows how far it has got: it builds the container's Ubuntu from your
machine's own apt mirror and installs what CI jobs usually need (compilers, Java, Playwright's browser libraries and
fonts, NSIS and LLVM for Windows cross builds). Downloads try IPv4 first and give up on a stalled connection after a
minute, retrying, so a network whose IPv6 path stalls does not stall the install. At the end it checks the isolation
from inside the container and prints the result. If it stops part way (a lost connection, Ctrl+C), it ends its
downloads too; run the same command again and it picks up where it stopped. Over SSH, running it inside `tmux` keeps
it going when the connection drops.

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
sudo node-runner shell               # a shell inside the container, as jobs run
sudo node-runner update              # install the latest release of node-runner, if it is newer
sudo node-runner uninstall           # remove the runner, the container and the service
```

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
publish releases of this repository can then run code as root on the machine, without the owner looking first. The
download must match the checksum published with it, which catches a damaged download but not a bad release. Turn it
on only if you trust this repository's maintainers as much as the script you installed
([ADR-0004](docs/adr/0004-automatic-updates.md)).

The version before an update stays as `/usr/local/sbin/node-runner.previous`. To go back to it:

```sh
sudo node-runner set --auto-update off
sudo node-runner.previous upgrade
```

## For the repository's admin

- One machine can serve several repositories: `sudo node-runner register --url https://github.com/OWNER/OTHER`
  asks for that repository's token and adds a second runner in the same container.
- GitHub adds the labels `self-hosted`, `Linux` and `X64` (or `ARM64`). node-runner adds `node-runner`, so that tools
  can tell its runners from others (runners registered before 0.3.0 get it when they register again); `--labels`
  adds yours.
- GitHub cannot rename a runner: register it again under the new name, with a new token and the same labels, then
  delete the old entry, which stays behind as offline: `sudo node-runner unregister NAME` (`status` lists the names;
  it waits for a running job), then `sudo node-runner register --url https://github.com/OWNER/REPO --labels heavy
  --name NEW-NAME`.
- Removing access: delete the runner under *Settings > Actions > Runners*. `sudo node-runner unregister NAME` and
  `uninstall` clean up the machine.
- Jobs on this runner get `/sys/fs/cgroup/memory.max` and `cpu.max` with the owner's limits, to size test workers.

## How it works

`node-runner install` installs systemd-container, passt, nftables and debootstrap; builds an Ubuntu 24.04 tree in
`/var/lib/node-runner`; and runs it as the systemd service `node-runner` with systemd-nspawn: a user namespace
(the container's root is an unprivileged user on the machine), no init, the runners as an unprivileged user with
every capability dropped, and a network namespace of its own. The host loads nftables rules into that namespace
before connecting it to the network with pasta, a userspace network stack, so nothing on the machine's own
firewall or bridges changes and no port is opened. The CPU and memory limits are the service's `AllowedCPUs` and
`MemoryMax`; the disk is an ext4 filesystem in a sparse file, mounted where the container's files are. Details and the reasons: [ADR-0002](docs/adr/0002-container-per-node.md).

Files on the machine: `/usr/local/sbin/node-runner` (and `node-runner.previous` after an update),
`/etc/node-runner/` (settings, nothing secret), `/var/lib/node-runner/` (the container's disk `rootfs.img`, mounted on
`rootfs`, with its caches and job history), `/etc/systemd/system/node-runner.service` and the disk's mount unit
`var-lib-node\x2drunner-rootfs.mount`, with automatic updates `node-runner-update.timer` and
`node-runner-update.service` beside it, and while a change waits for a running job `node-runner-planned.service` and
`/etc/node-runner/planned.conf`. How stopping and waiting changes work: [ADR-0005](docs/adr/0005-stop-without-cutting-a-job-short.md).

## Development

```sh
mise run check     # shfmt, ShellCheck, convention check
mise run test      # unit tests, no root needed
mise run test:e2e  # a real install on THIS machine (root, Ubuntu 24.04): use a throwaway VM
```

CI runs all three; the end-to-end test installs node-runner on GitHub's Ubuntu 24.04 runners with a stand-in for the
GitHub runner and checks an install that stops part way, isolation, limits, restarts, pause, a proxy, a second
registration, upgrade, updates from stand-in releases and uninstall.

Releases: bump `VERSION` in the script, merge, then publish a release named `vX.Y.Z` on GitHub's release page (or
push the tag); the `release` workflow attaches `node-runner` and `node-runner.sha256`, which `update` downloads.
Rules for contributors (people and agents): [AGENTS.md](AGENTS.md).

## License

[MIT](LICENSE)
