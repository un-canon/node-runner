#!/bin/bash
# One job of the stand-in runner (tests/fake-runner/run.sh), run as bin/Runner.Worker. Like the real worker it runs
# the job hooks around the steps (with bash -e, as its children), so the job is "running" for node-runner from the
# first hook to the last; it gives the job a RUNNER_TRACKING_ID and, after the job-completed hook, ends the processes
# the job left that carry it. After the last step it logs "Job result after all job steps finish" and reports the job
# to GitHub (here: it takes 2 s), then exits. A shutdown from the listener (SIGTERM) fails the job while the steps run
# and changes nothing after them, as in the real worker. $1: the job's log, $2: seconds the steps take, $3: "quiet"
# for a job that never logs its result. When its steps start and end, and when it exits, goes to steps.log: the test
# sees from it which jobs ran at once.
here=$(cd "$(dirname "$0")" && pwd)
log=$1
export RUNNER_WORKSPACE=$here/_work/example GITHUB_WORKSPACE=$here/_work/example/example
export RUNNER_TRACKING_ID=fake_$$_$RANDOM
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
hook() { bash --noprofile --norc -e -o pipefail "$1"; }
# "Cleaning up orphan processes": what the job started, by its RUNNER_TRACKING_ID
orphans() {
  local p
  for p in /proc/[0-9]*; do
    [ "${p#/proc/}" = $$ ] && continue
    tr '\0' '\n' <"$p/environ" 2>/dev/null | grep -qx "RUNNER_TRACKING_ID=$RUNNER_TRACKING_ID" || continue
    kill "${p#/proc/}" 2>/dev/null && echo "fake runner: Terminate orphan process: pid (${p#/proc/})"
  done
}
echo "fake runner: job started, memory.max $(cat /sys/fs/cgroup/memory.max 2>/dev/null)"
hook "$ACTIONS_RUNNER_HOOK_JOB_STARTED"
echo "start $EPOCHREALTIME" >>"$here/steps.log"
in_step sleep "$2"
in_step timeout 2 sh -c 'while :; do :; done'
head -c 1000000 /dev/zero >"$GITHUB_WORKSPACE/example-setup.exe"
# what a job leaves in /tmp, readable to all, also as an unpacked directory with an old date
echo 'a secret of the job' >"/tmp/example-job-$$"
mkdir -p "/tmp/example-unpacked-$$/sub" && touch -d 2000-01-01 "/tmp/example-unpacked-$$"
# a process the job leaves behind, for the clean-up
sleep 600 &
echo "end $EPOCHREALTIME" >>"$here/steps.log"
hook "$ACTIONS_RUNNER_HOOK_JOB_COMPLETED"
orphans
# the steps are done: the result stands
trap '' TERM
if [ "${3:-}" != quiet ]; then
  echo "[$(date -u '+%Y-%m-%d %H:%M:%SZ') INFO JobRunner] Job result after all job steps finish: Succeeded" >>"$log"
fi
sleep 2
echo "fake runner: job done ($(find "$GITHUB_WORKSPACE" -mindepth 1 | wc -l) files left in the workspace)"
echo "exit $EPOCHREALTIME" >>"$here/steps.log"
