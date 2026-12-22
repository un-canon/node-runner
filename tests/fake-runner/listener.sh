#!/bin/bash
# The stand-in runner's listener (see run.sh), run as bin/Runner.Listener. Files in this directory ask it for work:
#   job        a job is queued: it holds the seconds the job's steps take; the listener removes it when it takes it
#   exit-code  the listener exits with this code
# Like the real listener it takes a job only when it has none, writes a _diag/Worker_*.log for each job, and on
# SIGTERM cancels the running job and ends. With --once it takes one job, then exits 0.
here=$(cd "$(dirname "$0")" && pwd)
cd "$here" || exit 1
set -a
. ./.env
set +a
once=0
[ "${1:-}" = --once ] && once=1
worker=''
cancel() {
  if [ -n "$worker" ]; then
    kill -TERM "$worker" 2>/dev/null
    wait "$worker"
    echo 'fake runner: job cancelled'
  fi
  echo 'fake runner: stopping on SIGTERM'
  exit 0
}
trap cancel TERM

job() {
  # a copy of bash, so that the process is named Runner.Worker, as node-runner looks for
  [ -x bin/Runner.Worker ] || cp /usr/bin/bash bin/Runner.Worker
  mkdir -p _diag
  : >"_diag/Worker_$(date -u +%Y%m%d-%H%M%S-%N)-utc.log"
  echo "$(date -u '+%Y-%m-%d %H:%M:%SZ'): Running job: example"
  bin/Runner.Worker "$here/job.sh" "$1" &
  worker=$!
  wait "$worker"
  worker=''
}

echo 'Connected to GitHub'
echo "$(date -u '+%Y-%m-%d %H:%M:%SZ'): Listening for Jobs"
while :; do
  if [ -f exit-code ]; then
    code=$(cat exit-code)
    rm -f exit-code
    echo "fake runner: exiting with $code"
    exit "$code"
  fi
  if [ -f job ]; then
    seconds=$(cat job)
    rm -f job
    job "$seconds"
    if [ "$once" = 1 ]; then
      echo 'fake runner: one job done (--once)'
      exit 0
    fi
  fi
  sleep 1 &
  wait $!
done
