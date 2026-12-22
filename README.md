# node-runner

A self-hosted [GitHub Actions](https://docs.github.com/actions) runner for an Ubuntu 24.04 machine you do not want to
hand over. Jobs run in a container of their own, as an unprivileged user: they cannot become root, see none of the
machine's files, and reach only the public internet, never the machine itself, its local network or cloud metadata
addresses. The machine's owner decides how many CPUs and how much memory jobs get, and can change it at any time.

It is one bash script. Read it before you run it as root: [`node-runner`](node-runner).

## Install

On Ubuntu 24.04 or later (x86_64 or arm64; a physical machine or a full virtual machine, not an LXC container):

```sh
curl -fsSLO https://raw.githubusercontent.com/un-canon/node-runner/v0.1.0/node-runner
sudo bash node-runner install --url https://github.com/OWNER/REPO --labels heavy --cpus 8 --memory 16
```

The installer asks for anything you leave out, then for the **registration token** (input hidden). The token comes
from an admin of the repository: *Settings > Actions > Runners > New self-hosted runner* shows it in the
`./config.sh --url ... --token XXXXX` line, or `gh api -X POST repos/OWNER/REPO/actions/runners/registration-token
--jq .token` prints one. It is valid for one hour, is used once and is never stored ([ADR-0003](docs/adr/0003-registration-token.md)).

The first install takes a few minutes: it builds the container's Ubuntu from your machine's own apt mirror and
installs what CI jobs usually need (compilers, Java, Playwright's browser libraries and fonts, NSIS and LLVM for
Windows cross builds). At the end it checks the isolation from inside the container and prints the result.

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
| reach the public internet, with DNS | see the machine's files or other users' processes |
| keep tool caches in their home between jobs | reach the machine's own services (loopback or its addresses) |
| build packages and installers | reach private, link-local (cloud metadata) or other reserved addresses |
| | run Docker (use GitHub's hosted runners for `services:` and container jobs) |

`sudo node-runner check` proves the right-hand column from inside the running container at any time.

## For the machine's owner

```sh
sudo node-runner status              # what it is doing, its limits, its runners and the jobs done
sudo node-runner set --cpus 6        # change the limits; CPU and memory changes apply at once
sudo node-runner set --memory 12
sudo node-runner pause               # take no jobs, also after a reboot (waits for a running job)
sudo node-runner resume
sudo node-runner logs -f             # the runners' output
sudo node-runner shell               # a shell inside the container, as jobs run
sudo node-runner uninstall           # remove the runner, the container and the service
```

**CPUs.** `--cpus N` counts hardware threads, as `nproc` does. Whole cores are given first, starting from the
highest-numbered core, so jobs and your own programs share as few cores as possible: on a 16-core, 32-thread processor
`--cpus 8` is 4 whole cores. `--cores N` gives N whole cores with all their threads, and `--cpu-list 8-15,24-31`
names the CPUs exactly. **Memory** is a hard limit for everything jobs run, without swap.

**Restricted networks.** If GitHub is slow or blocked where the machine is, give the runner and its jobs an HTTP
proxy: `--proxy http://127.0.0.1:7890` (a proxy on the machine itself) or `--proxy http://192.168.1.10:7890` (one on
your network). Jobs can reach the proxy's port and nothing else on your network. Other private endpoints jobs need,
such as a package cache, are opened one by one with `--allow 192.168.1.20:3142`.

**Stopping it.** `pause`, or shut the machine down. GitHub sends no jobs to an offline runner; jobs that ask only for
its labels wait until it is back. The repository's admins can also delete the runner in the repository's settings,
which cuts it off at once.

## For the repository's admin

- One machine can serve several repositories: `sudo node-runner register --url https://github.com/OWNER/OTHER`
  asks for that repository's token and adds a second runner in the same container.
- GitHub adds the labels `self-hosted`, `Linux` and `X64` (or `ARM64`); `--labels` adds yours.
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
`MemoryMax`. Details and the reasons: [ADR-0002](docs/adr/0002-container-per-node.md).

Files on the machine: `/usr/local/sbin/node-runner`, `/etc/node-runner/` (settings, nothing secret),
`/var/lib/node-runner/` (the container, its caches and job history), `/etc/systemd/system/node-runner.service`.

## Development

```sh
mise run check     # shfmt, ShellCheck, convention check
mise run test      # unit tests, no root needed
mise run test:e2e  # a real install on THIS machine (root, Ubuntu 24.04): use a throwaway VM
```

CI runs all three; the end-to-end test installs node-runner on GitHub's Ubuntu 24.04 runners with a stand-in for the
GitHub runner and checks isolation, limits, restarts, pause, a proxy, a second registration, upgrade and uninstall.
Rules for contributors (people and agents): [AGENTS.md](AGENTS.md).

## License

[MIT](LICENSE)
