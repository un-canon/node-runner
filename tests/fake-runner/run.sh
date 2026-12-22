#!/bin/bash
# Test stand-in for the GitHub Actions runner's run.sh, used by tests/e2e.sh. It connects to nothing. Like the real
# runner it reads .env, runs each job (hooks and steps, job.sh) in a process named Runner.Worker, and stops on SIGTERM.
# One job runs at start; the test asks for more, or for an exit code, through files in this directory.
cd "$(dirname "$0")" || exit 1
here=$PWD
[ -f .runner ] || {
  echo 'not configured'
  exit 1
}
set -a
. ./.env
set +a
trap 'echo "fake runner: stopping on SIGTERM"; exit 0' TERM
trap 'echo "fake runner: stopping on SIGINT"; exit 0' INT

job() {
  # a copy of bash, so that the process is named Runner.Worker, as node-runner looks for
  cp /usr/bin/bash bin/Runner.Worker
  bin/Runner.Worker "$here/job.sh" "$1" &
  wait $!
}

echo 'Connected to GitHub'
job 1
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
  fi
  sleep 1 &
  wait $!
done
