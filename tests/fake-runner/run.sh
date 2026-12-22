#!/bin/bash
# Test stand-in for the GitHub Actions runner's run.sh, used by tests/e2e.sh. It connects to nothing. Like the real
# runner, run.sh starts the listener (bin/Runner.Listener, here listener.sh) and waits for it, without forwarding any
# signal; the listener runs each job (hooks and steps, job.sh) in a process named Runner.Worker. With --once the
# listener takes one job and exits, leaving later jobs for the next listener; on SIGTERM it cancels a running job and
# exits. The test asks for a job or an exit code through files in this directory (see listener.sh).
# Unlike the real run.sh, which turns most of the listener's exit codes into 0, this one passes the code on, so the
# test can make a runner fail.
cd "$(dirname "$0")" || exit 1
[ -f .runner ] || {
  echo 'not configured'
  exit 1
}
# a copy of bash, so that the process is named Runner.Listener and runs bin/Runner.Listener, as node-runner looks for
[ -x bin/Runner.Listener ] || cp /usr/bin/bash bin/Runner.Listener
bin/Runner.Listener ./listener.sh "$@"
