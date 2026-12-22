#!/bin/bash
# The stand-in runner's listener (see run.sh), run as bin/Runner.Listener. Files in this directory ask it for work:
#   job        a job is queued: it holds the seconds the job's steps take, and "quiet" after them for a job whose
#              worker never logs its result (as when a job fails to start); the listener removes it when it takes it
#   exit-code  the listener exits with this code
#   say        lines the listener prints as its own, as the real one prints what it has to say about its connection
# Like the real listener it takes a job only when it has none and takes the next one as soon as the worker has
# exited, as GitHub hands a queued job to a runner that reports itself idle again. It writes a _diag/Worker_*.log for
# each job, and prints the job's start and its result as the real one does. On SIGTERM it stops taking jobs at once,
# tells a running worker to shut down, and exits once the worker has.
here=$(cd "$(dirname "$0")" && pwd)
cd "$here" || exit 1
set -a
. ./.env
set +a
worker=''
shutdown() {
  if [ -n "$worker" ]; then
    kill -TERM "$worker" 2>/dev/null
    wait "$worker"
  fi
  echo 'fake runner: stopping on SIGTERM'
  exit 0
}
trap shutdown TERM

job() {
  # a copy of bash, so that the process is named Runner.Worker, as node-runner looks for; started by its full path,
  # as the real listener starts it
  [ -x bin/Runner.Worker ] || cp /usr/bin/bash bin/Runner.Worker
  mkdir -p _diag
  local log result=Succeeded
  log=$here/_diag/Worker_$(date -u +%Y%m%d-%H%M%S-%N)-utc.log
  : >"$log"
  echo "$(date -u '+%Y-%m-%d %H:%M:%SZ'): Running job: example"
  "$here/bin/Runner.Worker" "$here/job.sh" "$log" "$@" &
  worker=$!
  wait "$worker" || result=Failed
  worker=''
  echo "$(date -u '+%Y-%m-%d %H:%M:%SZ'): Job example completed with result: $result"
}

# a file of the runner's own in /tmp, as .NET makes for the real one: it stays while the runner runs
: >"/tmp/fake-runner-listener-$$"
echo 'Connected to GitHub'
echo "$(date -u '+%Y-%m-%d %H:%M:%SZ'): Listening for Jobs"
while :; do
  if [ -f exit-code ]; then
    code=$(cat exit-code)
    rm -f exit-code
    echo "fake runner: exiting with $code"
    exit "$code"
  fi
  if [ -f say ]; then
    cat say
    rm -f say
  fi
  if [ -f job ]; then
    read -r -a args <job
    rm -f job
    job "${args[@]}"
    continue
  fi
  sleep 1 &
  wait $!
done
