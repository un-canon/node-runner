#!/bin/bash
# One job of the stand-in runner (tests/fake-runner/run.sh), run as bin/Runner.Worker. Like the real worker it runs
# the job hooks around the steps, so the job is "running" for node-runner from the first hook to the last. After the
# last step it logs "Job result after all job steps finish" and reports the job to GitHub (here: it takes 2 s), then
# exits. A shutdown from the listener (SIGTERM) fails the job while the steps run and changes nothing after them, as
# in the real worker. $1: the job's log, $2: seconds the steps take, $3: "quiet" for a job that never logs its result.
here=$(cd "$(dirname "$0")" && pwd)
log=$1
export RUNNER_WORKSPACE=$here/_work/example GITHUB_WORKSPACE=$here/_work/example/example
mkdir -p "$GITHUB_WORKSPACE"
child=''
shutdown() {
  [ -z "$child" ] || kill "$child" 2>/dev/null
  echo 'fake runner: job failed: The runner has received a shutdown signal'
  echo "[$(date -u '+%Y-%m-%d %H:%M:%SZ') INFO JobRunner] Job result after all job steps finish: Failed" >>"$log"
  exit 1
}
trap shutdown TERM
in_step() {
  "$@" &
  child=$!
  wait "$child"
  child=''
}
echo "fake runner: job started, memory.max $(cat /sys/fs/cgroup/memory.max 2>/dev/null)"
"$ACTIONS_RUNNER_HOOK_JOB_STARTED"
in_step sleep "$2"
in_step timeout 2 sh -c 'while :; do :; done'
head -c 1000000 /dev/zero >"$GITHUB_WORKSPACE/example-setup.exe"
"$ACTIONS_RUNNER_HOOK_JOB_COMPLETED"
# the steps are done: the result stands
trap '' TERM
if [ "${3:-}" != quiet ]; then
  echo "[$(date -u '+%Y-%m-%d %H:%M:%SZ') INFO JobRunner] Job result after all job steps finish: Succeeded" >>"$log"
fi
sleep 2
echo "fake runner: job done ($(find "$GITHUB_WORKSPACE" -mindepth 1 | wc -l) files left in the workspace)"
