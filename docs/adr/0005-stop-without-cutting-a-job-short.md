# ADR-0005: A node stops taking jobs at once and lets the running one finish; changes that would cut it short wait

- Status: accepted

## Context

node-runner stops its runners for `pause`, `upgrade` (and `update`), `register`, `unregister` and `uninstall`, and
for `set` when the container must restart (a new proxy or allow list). Some changes would also hurt a running job
without a restart: with less memory than the job already uses, the kernel kills it. The owner may also want a change
only once the running job is done, for example fewer CPUs.

Up to 0.2.0 node-runner waited until no job ran, then stopped the service. Both halves failed on the first owner's
machine:

- On a busy repository a runner is never idle for long: it takes the next queued job as soon as its worker exits. A
  rename (`unregister`, then `register`) waited through two jobs until the person used `--now`.
- Stopping the service sent SIGTERM to `run.sh`, which forwards no signal; the listener was killed at the stop
  timeout, so GitHub kept the job "in progress" until its lease ran out (about 10 minutes) and refused to delete the
  runner meanwhile.

What the GitHub runner (2.339.1) does, read in its source:

- The listener reports its status on every poll of GitHub's broker: Busy from the start of a job, Online again only
  after the job's worker has exited.
- The worker reports the job's result to GitHub itself. After the last step, the job-completed hook (a post step)
  and the job's finalization, it logs `Job result after all job steps finish`, then reports.
- SIGTERM (or SIGINT) to the listener stops its polling, tells a running worker to shut down (a job in a step fails:
  "The runner has received a shutdown signal"; once the steps are done the result no longer changes), deletes the
  session and exits.
- `run.sh --once` (one job, then exit) has races its maintainers acknowledge: a job can be handed to a runner that is
  exiting, and fails about 10 minutes later as lost (actions/runner#510, #4703).

### Options considered

- **Wait until idle** (0.2.0): never ends on a busy repository.
- **`--once` for every job**, not restarted during a drain: loses the jobs the race hands out.
- **Take the runner out of rotation through GitHub's API** (remove its labels, disable it): needs a token with admin
  rights on the repository, which node-runner never keeps (ADR-0003).
- **Stop the listener between the job's last step and its report**: GitHub's last status from the listener is Busy,
  so it hands the runner no new job, and the worker reports the result that is already decided.

## Decision

- **Drain.** The container's start script supervises the runners. On SIGUSR1 it drains: a runner without a job gets
  SIGTERM at once (to `Runner.Listener` itself, not `run.sh`); for a runner with a job it reads the job's worker log
  every 0.1 s and sends SIGTERM as soon as `Job result after all job steps finish` appears. A job that ends without
  that line (it failed to start) leaves the runner able to take another job: the script then waits up to 5 s and
  stops the runner; a job it took meanwhile is stopped once it runs (GitHub shows it failed, and it can be re-run)
  rather than while the runner fetches it, which GitHub would report only after 10 minutes. The command that drained
  says so. SIGUSR2 calls the drain off: runners it stopped start again. SIGTERM (`--now`, a shutdown) stops every
  listener at once.
- **Commands that stop the runners** drain and wait until the container has stopped; Ctrl+C on that wait calls the
  drain off. A container whose start script predates the drain (upkeep 3) gets the old wait for idle until `upgrade`.
- **Changes that wait for the running job.** `set` does not apply a change that would cut a running job short (less
  memory; a new proxy or allow list), or any change given with `--after-job`, while a job runs. It writes the node's
  new settings to `/etc/node-runner/planned.conf`, keeps the current ones, and starts `node-runner-planned.service`:
  a oneshot that drains (sending SIGUSR1 again every 2 s, so a container that restarts meanwhile drains too), waits
  until the container has stopped, makes the change under the node's lock, queues the runner's start and removes
  itself without reloading systemd (see the amendment); a paused node stays paused. The service is ordered before `node-runner.service` and enabled while a change
  waits, so a change cut short by a shutdown is made at the next boot, before the runners start; making it is
  idempotent. Should making it fail, the runner starts again as it was and `status` says so. `status` shows a
  waiting change; `set --cancel` calls it off (SIGUSR2, no restart). While a change waits, the other commands that
  change the node refuse, and the automatic update waits for its next look.

## Consequences

- A node that stops takes no new job from that moment; the running job keeps its result, and the node stops seconds
  after it.
- `--now` and a shutdown fail a running job on GitHub at once ("The runner has received a shutdown signal"), so it can
  be re-run without waiting for its lease to run out.
- The drain depends on one line of the worker's log. A runner release that drops or rewords it turns every drain
  into the 5 s window: the running job's result still stands, but a job taken in that window is stopped. The fake
  runner of the end-to-end test logs the same line; a new runner pin is checked against the worker's source.
- While a change waits, the planned service's start job stays open for as long as the job runs; a manual
  `systemctl start node-runner` meanwhile waits for it.

## Amendment (0.5.1): the planned service removes itself without reloading systemd

On the first owner's node a first disk cap, planned during a job, was made, but the runner did not start again. The
planned service's journal says "made the planned change", then, in the same second, "start operation timed out.
Terminating." The service had removed its own unit file and reloaded systemd. A unit whose file is gone loads as
not-found, without the settings of that file: `TimeoutStartSec=infinity` gave way to systemd's default (90 s). After a
reload systemd counts a start timeout from when the start began (`service_coldplug_timeout` in systemd 255), and the
service had waited more than two minutes for the job, so systemd killed it at once, before it started the runner. The
end-to-end test's planned changes waited about ten seconds and never came near the 90 s.

- The service queues the runner's start (`systemctl start --no-block`) before it removes itself. The start runs once
  the service has ended, as the runner is ordered after it, whether the service ends normally or is killed.
- It removes itself with `systemctl disable --no-reload` and the file, and does not reload systemd; systemd forgets
  the unit at its next reload. Other commands that remove it (`set --cancel`, `uninstall`) stop it first and reload.
- `upgrade` clears a planned service that systemd still lists as failed while no change waits (0.5.0 left one behind
  this way, which kept the machine "degraded"); `uninstall` clears every node-runner unit that failed.
- `status` says `starting`, `stopping` or `restarting after a failure` while systemd does so, where it said `stopped`,
  and for a node that should run but does not, how to start it again.
- The end-to-end test plans a change during a job that runs longer than 90 s after the plan, in both package sets,
  and checks that the planned service did not fail and that the runner listens again.
- From 0.6.0 the planned service exits 0 when it is stopped while it waits (`set --cancel`, a shutdown). It exited
  143, which systemd counts as a failure for a service it stops, so after every `set --cancel` it listed the service
  as failed and the machine as "degraded". The change still waits after a shutdown: the service stays enabled.
