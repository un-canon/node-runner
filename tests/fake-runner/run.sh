#!/bin/bash
# Test stand-in for the GitHub Actions runner's run.sh, used by tests/e2e.sh. It connects to nothing. Like the real
# runner it reads .env, runs each job between the two job hooks with the steps in a Runner.Worker process, and stops
# on SIGTERM. One job runs at start; the test asks for more, or for an exit code, through files in this directory.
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
  export RUNNER_WORKSPACE=$here/_work/example GITHUB_WORKSPACE=$here/_work/example/example
  mkdir -p "$GITHUB_WORKSPACE"
  "$ACTIONS_RUNNER_HOOK_JOB_STARTED"
  cp /usr/bin/sleep bin/Runner.Worker
  bin/Runner.Worker "$1" &
  wait $!
  timeout 2 sh -c 'while :; do :; done'
  head -c 1000000 /dev/zero >"$GITHUB_WORKSPACE/example-setup.exe"
  "$ACTIONS_RUNNER_HOOK_JOB_COMPLETED"
  echo "fake runner: job done ($(ls -A "$GITHUB_WORKSPACE" | wc -l) files left in the workspace)"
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
