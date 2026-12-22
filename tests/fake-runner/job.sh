#!/bin/bash
# One job of the stand-in runner (tests/fake-runner/run.sh). Like the real Runner.Worker it runs the job hooks around
# the steps, so the job is "running" for node-runner from the first hook to the last. $1: seconds the steps take.
here=$(cd "$(dirname "$0")" && pwd)
export RUNNER_WORKSPACE=$here/_work/example GITHUB_WORKSPACE=$here/_work/example/example
mkdir -p "$GITHUB_WORKSPACE"
"$ACTIONS_RUNNER_HOOK_JOB_STARTED"
sleep "$1"
timeout 2 sh -c 'while :; do :; done'
head -c 1000000 /dev/zero >"$GITHUB_WORKSPACE/example-setup.exe"
"$ACTIONS_RUNNER_HOOK_JOB_COMPLETED"
echo "fake runner: job done ($(find "$GITHUB_WORKSPACE" -mindepth 1 | wc -l) files left in the workspace)"
