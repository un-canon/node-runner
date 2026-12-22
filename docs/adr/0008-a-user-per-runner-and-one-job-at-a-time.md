# ADR-0008: Each runner has its own user, and a node runs one job at a time

- Status: accepted

## Context

A node can serve several repositories: `register` adds a runner (a directory under `/opt/actions-runner`) to the
node's one container (ADR-0002). Up to 0.6.0 every runner ran as the same user, `runner`, with one home, so a job
from one repository could:

- read another runner's `.credentials` and `.credentials_rsaparams`, the key it holds with GitHub, and so take that
  repository's jobs and their secrets;
- change another runner's programs, read the checkouts and tool caches of another repository's jobs, kill another
  runner, and read the command lines of another repository's running jobs in `/proc`.

That is acceptable while one repository's people are trusted with another's secrets, but a compromised dependency in
one repository's build would reach every repository on the node.

All runners also share the container's CPUs and memory, and every job reads the whole limit (`nproc`, `memory.max`)
to size its test workers. Two jobs at once on a node sized for one each take all of the memory, and the kernel kills
one. GitHub cannot be told to give a machine one job at a time across repositories: runners of a personal account's
repositories belong to one repository each.

The start script (the container's payload) ran as `runner` with no capabilities, so it could not start a runner as
any other user.

What the GitHub runner (2.339.1) does with job hooks, read in its source:

- It runs a `.sh` hook as `bash --noprofile --norc -e -o pipefail PATH`, a child of `Runner.Worker`. The job-started
  hook runs as the step "Set up runner", before the job's own steps, and its output is in the job's log; the
  job-completed hook is the last step ("Complete runner").
- After the completed hook, the worker ends every process started during the job whose environment carries the
  job's `RUNNER_TRACKING_ID` ("Cleaning up orphan processes"), logs `Job result after all job steps finish`, reports
  the result and exits.
- When a hook exits while one of its children keeps the hook's stdout or stderr open, the runner waits 5 seconds and
  then kills the hook's process tree.

### Options considered

- **A container per runner.** The strongest separation (a process namespace, an id range and a `/tmp` each), but
  every part of node-runner works on one container: the network, the limits, the drain, planned changes, the disk
  image, `status`, `check`. It would be a rewrite, with a copy of the tree per repository.
- **A user per runner, in the one container.** Users keep each runner's files and processes apart; the container and
  everything around it stay as they are. The start script needs the right to start a runner as another user.
- **One runner per node**, for one job at a time: an owner would need a machine per repository.
- **Stopping the other listeners while a job runs**, so that GitHub gives the queue to other machines: a job handed
  out just as a listener stops is lost and fails after about 10 minutes (the race of ADR-0005), and every listener
  would restart after every job.
- **A lock in the job-started hook**: a job that gets the node while another runs waits in "Set up runner", says so
  in its log, and starts once the other has finished.

## Decision

- **A user per runner.** The first runner of a node runs as `runner` (uid 1001), each further one as `runnerN` (uid
  1000 + N, with the lowest N no runner uses). A runner's directory and home belong to its user only (mode 0700).
  `register` creates the user; `unregister` removes the user with every file of theirs in the container, and so does
  `register` before it gives a user to a new runner, so that no repository inherits another's caches. At upkeep 5 the
  runners that shared `runner` move to users of their own: the first keeps `runner` and its home, each other one gets
  a new user with an empty home.
- **The start script runs as root inside the container's user namespace** (an unprivileged id range on the machine,
  ADR-0002) with four capabilities and no new privileges: CAP_SETUID and CAP_SETGID to start each runner as its user,
  CAP_SETPCAP to empty that process's capability bounding set, and CAP_KILL to pass the host's signals on. It starts,
  for each runner, a supervisor as the runner's user (setpriv: its uid and gid, no capabilities, an empty bounding
  set, no new privileges). The supervisor runs its runner as before (one runner each: the drain of ADR-0005) and ends
  with what happened: stopped for good, stopped by a drain (it starts again when the drain is called off), or failed
  (the container restarts once the other runners have finished their jobs). The start script reads nothing a runner
  can write: the host's SIGUSR1, SIGUSR2 and SIGTERM come to it; it writes the node's state (taking jobs, draining,
  stopping) to a file only root can change and wakes the supervisors with SIGURG, whose default action is to ignore
  it, so a supervisor that is still starting is not killed by it and reads the state once it is ready.
- **Other users' processes are hidden.** Before the container's network comes up, and so before any runner starts,
  the host remounts the container's `/proc` with `hidepid=invisible`: a job sees only its own user's processes. The
  host's own `mount` does it, in the container's mount namespace (`mount -N`), so no program of the container runs
  as the machine's root. (The container's `mount` is set-uid to the container's root: started from the host through
  `nsenter --mount`, it runs as that unprivileged id and may not mount.) A remount sets the mount's flags anew, so it
  names the `nosuid`, `nodev` and `noexec` nspawn mounted `/proc` with.
- **One job at a time.** The start script creates `/run/node-runner/job.lock` (root's, readable by all). The
  job-started hook takes the lock before anything else. While another job holds it, the hook says in the job's log
  that the job waits for the node's other job, marks `_history/waiting` for `status`, and once it has the lock says
  how long the job waited. It then leaves a process that holds the lock until the job's worker exits, so the next
  job starts after this one's completed hook, its clean-up and its report: that process drops `RUNNER_TRACKING_ID`
  (the clean-up would end it early) and keeps no stdout or stderr (the runner would wait for them, then kill it). A
  hook that cannot open the lock lets its job run; the hooks never fail a job.
- **What a job leaves in the shared temporary directories goes with it.** `/tmp`, `/var/tmp` and `/dev/shm` are the
  container's, shared by every runner. The job-started hook lists, by inode, what the runner's user has at the top
  of each; the job-completed hook deletes whatever of that user's is there and was not, before the lock goes to the
  next job. What the runner made before the job (the .NET runtime's files) stays. A supervisor that starts its
  runner deletes everything of its user's in `/tmp`, as a job that was cut off never ran its completed hook.
- `check` runs its probe as each runner's user. With more than one runner it also checks, as each user, that no
  other runner's directory or home can be read and none of its processes seen; from the host it checks that the
  start script has exactly the four capabilities, and that the container's `/proc` hides other users' processes and
  is still `nosuid`, `nodev` and `noexec`. `shell --runner KEY` opens a shell as that runner's user.

## Consequences

- A job from one repository can no longer read another runner's key, checkouts or caches, change its programs, or
  see or signal its processes.
- Still shared: `/tmp`, `/var/tmp` and `/dev/shm` while a job runs (files a job puts into a directory of its user's
  that was there before it started stay; a job cut off before its completed hook leaves its files until its runner
  starts again), the network namespace (with one job at a time only a leftover process can listen while another
  repository's job runs), and the limits.
- A job that gets a node while another job runs waits: GitHub shows it in progress, the wait counts toward its
  timeout, and no other machine takes it meanwhile. A drain waits for both jobs.
- The start script is the one root process in the container, with four capabilities; jobs still never get root or a
  capability.
- Jobs no longer see the container's PID 1 or the start script. A tool that reads `/proc/1` finds nothing.
- The job-completed hook's CPU time is the container's, and with one job at a time it is the job's alone.
- A runner moved to its own user at upkeep 5 starts with an empty home: its tool caches download again once.
- The service starts the root start script only once the container's setup has it (upkeep 5): an older start script
  would start every runner as root. An upgrade cut off between the two leaves a start script that is not root; it
  starts no runner and says so, and the node waits for `upgrade`, or the next automatic update, to finish.
