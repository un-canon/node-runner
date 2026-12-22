#!/usr/bin/env bash
# End-to-end test of node-runner on a disposable Ubuntu 24.04 machine; CI runs it on GitHub's ubuntu-24.04 runners.
#
# It installs node-runner for real (container, network, limits, service) with a stand-in for the GitHub runner
# (tests/fake-runner), after an install that stops part way, then checks the isolation, the limits and live changes to
# them, the job hooks, restarts, pause and resume, the proxy, a second registration (with a user of its own, and one job
# at a time on the node), upgrade (also of a node whose runners shared one user), the container's disk,
# reports to a stand-in monitor (tests/fake-monitor.sh) and the faults they carry,
# updates from stand-in releases (tests make them from this script), and that uninstall leaves nothing behind.
#
# Usage: sudo tests/e2e.sh [base|ci]     (the container's package set; ci is what a real install gets. With ci the
#                                          install caps the container's disk; with base it has no cap until set --disk)
set -uo pipefail
packages=${1:-base}
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script=$here/../node-runner
nr=/usr/local/sbin/node-runner
rootfs=/var/lib/node-runner/rootfs
runners=$rootfs/opt/actions-runner
image=/var/lib/node-runner/rootfs.img
mount_unit='var-lib-node\x2drunner-rootfs.mount'
[[ $EUID -eq 0 ]] || {
  echo "run as root: sudo $0" >&2
  exit 1
}

# A stock Ubuntu 24.04 lets AppArmor restrict unprivileged user namespaces; GitHub's images may lift that. Test as on
# a stock machine.
userns=/proc/sys/kernel/apparmor_restrict_unprivileged_userns
if [[ -w $userns ]]; then
  echo "AppArmor restriction of unprivileged user namespaces: $(cat "$userns") here, 1 for this test"
  echo 1 >"$userns"
fi

# The disk checks give the container disks of 8 to 10 GB while node-runner keeps 10 GB of this machine's disk free
free=$(df -BG --output=avail /var/lib | tail -n 1 | tr -dc 0-9)
echo "free on this machine's disk: $free GB"
((free >= 24)) || {
  echo "this test needs 24 GB free in /var/lib; free some space first" >&2
  exit 1
}

step() { printf '\n\033[1m### %s\033[0m\n' "$*"; }
diagnostics() {
  systemctl status node-runner --no-pager -l 2>&1 | head -n 30
  journalctl -u node-runner --no-pager -n 120 -o short-precise 2>&1
  systemctl status node-runner-planned --no-pager -l 2>&1 | head -n 20
  journalctl -u node-runner-planned --no-pager -n 40 -o short-precise 2>&1
  systemctl status "$mount_unit" --no-pager -l 2>&1 | head -n 12
  journalctl -u node-runner-report --no-pager -n 40 -o short-precise 2>&1
  [[ ! -d $monitor ]] || tail -n 20 "$work/socat.log" "$(last_request).body" 2>&1
  df -h /var/lib "$rootfs" 2>&1
  ls -lsh /var/lib/node-runner 2>&1
  local d
  for d in "$runners"/*/; do
    [[ -d $d ]] || continue
    printf -- '--- %s\n' "$d"
    ls -lan "$d" "$d/_history" "$d/_work/example/example" 2>&1 | head -n 60
    ls -lan "$d/_diag" 2>&1 | tail -n 5
    tail -n 5 "$d/_history/jobs.jsonl" 2>&1
    grep -E '^(ACTIONS_RUNNER_HOOK|LANG)' "$d/.env" 2>&1
    tail -n 6 "$d/steps.log" 2>&1
    # the job-completed hook as a job of this runner runs it, as its user, with its errors shown
    systemctl is-active --quiet node-runner &&
      "$nr" shell --runner "$(basename "$d")" -c "cd '${d#/var/lib/node-runner/rootfs}' && id && sed 's/^record 2>.*/record/' /usr/local/lib/node-runner/job-completed.sh >/tmp/hook-trace.\$\$.sh &&
        RUNNER_WORKSPACE=\$PWD/_work/example GITHUB_WORKSPACE=\$PWD/_work/example/example sh -x /tmp/hook-trace.\$\$.sh 2>&1 | tail -n 40; tail -n 2 _history/jobs.jsonl" 2>&1
  done
  # the node's state for the runners' supervisors, and the container's processes (uids as this machine sees them)
  systemctl is-active --quiet node-runner && "$nr" shell -c 'cat /run/node-runner/state' 2>&1
  local leader ns
  leader=$(machinectl show node-runner --property=Leader --value 2>/dev/null) &&
    ns=$(stat -Lc %i "/proc/$leader/ns/pid") &&
    ps -eo pidns,uid,pid,ppid,stat,lstart,args | awk -v ns="$ns" '$1 == ns' | head -n 40
}
fail() {
  printf '\033[31mFAIL\033[0m  %s\n' "$*"
  diagnostics
  exit 1
}
expect() {
  local what=$1
  shift
  if "$@"; then printf 'ok    %s\n' "$what"; else fail "$what"; fi
}
# wait_for SECONDS WHAT COMMAND...: retries COMMAND once a second
wait_for() {
  local seconds=$1 what=$2 i
  shift 2
  for ((i = 0; i < seconds; i++)); do
    if "$@" 2>/dev/null; then
      printf 'ok    %s (%ss)\n' "$what" "$i"
      return 0
    fi
    sleep 1
  done
  fail "$what (waited ${seconds}s)"
}
# How many times the runners have said "Listening for Jobs" on this machine. A step notes the count before it acts and
# waits for it to grow: a time stamp would also count a line from the same second, before the step.
listening() { journalctl -u node-runner -o cat --no-pager | grep -c 'Listening for Jobs' || true; }
# true once the runners said it $2 more times than the count $1
listening_since() { (($(listening) >= $1 + $2)); }
# true once the queued job was taken and runs: the listener removed the job file, and a worker runs. (A worker alone
# could be the previous job, which reports its result after its last step.)
# (No "| grep -q" here: with pipefail, status ends with SIGPIPE once grep has its match, and the check fails.)
running_job() { [[ ! -f $runners/example-one/job && $("$nr" status) == *'running a job'* ]]; }
# true once the job history has $1 lines (wait_for runs it again each second; a "$(...)" argument would be read once)
recorded() { [[ $(wc -l <"$history") == "$1" ]]; }
# true once $1 jobs have started since the machine's journal began
jobs_started() { (($(said 'fake runner: job started') >= $1)); }
# How many lines of the runners' output contain $1
said() { journalctl -u node-runner -o cat --no-pager | grep -c -- "$1" || true; }
# A command in the container, as a job runs
in_job() { "$nr" shell -c "$1"; }
reachable() { in_job "timeout 4 bash -c 'exec 3<>/dev/tcp/$1/$2'" >/dev/null 2>&1; }
not() { ! "$@"; }
eq() { [[ $1 == "$2" ]] || {
  printf '      expected %q, got %q\n' "$2" "$1"
  return 1
}; }
token() { tr -dc 'A-Z0-9' </dev/urandom 2>/dev/null | head -c 29; }
version_of() { "$1" version | cut -d' ' -f2; }
# The service's current run: it changes when the container restarts
invocation() { systemctl show node-runner --property=InvocationID --value; }
# release DIR VERSION: this node-runner as a release that says it is VERSION, with its checksum, as GitHub serves them
release() {
  mkdir -p "$1"
  sed "s/^readonly VERSION=.*/readonly VERSION=$2/" "$script" >"$1/node-runner"
  (cd "$1" && sha256sum node-runner >node-runner.sha256)
}
pasta_count() { pgrep -c '^pasta' || true; }
# true when none of the paths exists
gone() {
  local p
  for p; do
    [[ ! -e $p ]] || {
      printf '      still there: %s\n' "$p"
      return 1
    }
  done
}
# A planned service that failed and whose file is gone, as 0.5.0 could leave one; true when systemd lists it as failed
failed_planned_service() {
  printf '[Service]\nType=oneshot\nExecStart=/bin/false\n' >/etc/systemd/system/node-runner-planned.service
  systemctl daemon-reload
  systemctl start node-runner-planned.service 2>/dev/null
  rm /etc/systemd/system/node-runner-planned.service
  systemctl daemon-reload
  systemctl is-failed --quiet node-runner-planned.service
}
# true when systemd lists no node-runner unit, of any state
no_units() {
  local listed
  listed=$(systemctl list-units --all --plain --no-legend 'node-runner*')
  [[ -z $listed ]] || {
    printf '      still listed: %s\n' "$listed"
    return 1
  }
}
# true when the job whose steps.log (tests/fake-runner/job.sh) is $2 began its steps after the job in $1 had ended
ordered() {
  local first second
  first=$(sed -n 's/^exit //p' "$1" | tail -n 1)
  second=$(sed -n 's/^start //p' "$2" | tail -n 1)
  [[ -n $first && -n $second ]] && awk -v a="$first" -v b="$second" 'BEGIN { exit !(b > a) }' || {
    printf '      the first job ended at %s, the second began its steps at %s\n' "${first:-?}" "${second:-?}"
    return 1
  }
}
# The jobs' workers: processes named Runner.Worker in the container's PID namespace (pgrep alone also finds the worker
# of the CI job that runs this test), and true once there are $1 of them
worker_pids() {
  local ns pid
  ns=$(readlink "/proc/$(machinectl show node-runner --property=Leader --value 2>/dev/null)/ns/pid") || return 0
  for pid in $(pgrep -x Runner.Worker); do
    [[ $(readlink "/proc/$pid/ns/pid" 2>/dev/null) == "$ns" ]] && echo "$pid"
  done
  return 0
}
workers() { (($(worker_pids | wc -l) == $1)); }
# true when every worker runs in node-runner.service's cgroup or below it, so that its limits hold for them together
workers_in_service_cgroup() {
  local cg pid path n=0
  cg=$(systemctl show node-runner --property=ControlGroup --value)
  [[ -n $cg ]] || return 1
  for pid in $(worker_pids); do
    path=$(sed -n 's/^0:://p' "/proc/$pid/cgroup")
    [[ $path == "$cg" || $path == "$cg"/* ]] || {
      printf '      worker %s runs in %s, not under %s\n' "$pid" "$path" "$cg"
      return 1
    }
    n=$((n + 1))
  done
  ((n > 0))
}
# The container's size in a job: GB, as df rounds them up
disk_in_job() { in_job 'df -BG --output=size / | tail -n 1 | tr -dc 0-9'; }
# MB of this machine's disk that the container's image takes; true when that is less than $1
allocated() { du -BM "$image" | cut -f1 | tr -dc 0-9; }
allocated_below() { (($(allocated) < $1)); }
# true when the text $1 is in no file under the paths that exist (grep must run and find nothing). The container's
# network namespace, bind-mounted at /run/node-runner/netns, is not a file that can be read.
nowhere() {
  local text=$1 p paths=()
  shift
  for p; do [[ -e $p ]] && paths+=("$p"); done
  ((${#paths[@]})) || return 0
  grep -rqF --exclude=netns -- "$text" "${paths[@]}"
  [[ $? -eq 1 ]]
}
# The stand-in monitor's requests (tests/fake-monitor.sh): how many have come; true once more than $1 have; the newest
# one's files, without .headers or .body
requests() { find "$monitor" -name '*.body' | wc -l; }
more_requests() { (($(requests) > $1)); }
last_request() {
  local f
  f=$(find "$monitor" -name '*.body' | sort | tail -n 1)
  printf '%s' "${f%.body}"
}
# true when the newest report matches the jq filter, given last with jq's options before it
body_has() { jq -e "$@" >/dev/null 2>&1 <"$(last_request).body"; }
# a report now, as the report timer sends one, then body_has
reported() { systemctl start node-runner-report.service && body_has "$@"; }

work=$(mktemp -d)
listeners=()
# the stand-in monitor's requests, and the certificate this machine trusts for it while the test runs
monitor=$work/monitor
test_ca=/usr/local/share/ca-certificates/node-runner-test-monitor.crt
cleanup() {
  for p in "${listeners[@]}"; do kill "$p" 2>/dev/null; done
  if [[ -f $test_ca ]]; then
    rm -f "$test_ca"
    update-ca-certificates --fresh >/dev/null 2>&1
  fi
  rm -rf "$work"
}
trap cleanup EXIT

tar -C "$here/fake-runner" -czf "$work/runner.tgz" .
NODE_RUNNER_TEST_RUNNER_SHA256=$(sha256sum <"$work/runner.tgz" | cut -c1-64)
export NODE_RUNNER_TEST_RUNNER_SHA256
token1=$(token)

step "refusals before anything is installed"
expect "a token on the command line is refused" not bash "$script" install --token "$token1"
expect "a URL that is not a repository is refused" not bash "$script" install --url 'https://github.com/a/b;reboot' --yes
expect "running from a pipe is refused" not bash -c "cat '$script' | bash -s -- version"

step "an install that stops part way"
printf '%s\n' "$token1" | bash "$script" install --url https://github.com/example/one --mirror http://127.0.0.1:9/ubuntu/ \
  --runner-tarball "$work/runner.tgz" --token-stdin --yes >"$work/stopped.log" 2>&1
expect "an install whose container cannot be built fails" eq "$?" 1
expect "it says why" grep -q 'debootstrap failed' "$work/stopped.log"
expect "status says the install stopped part way" bash -c "'$nr' status | grep -q 'not set up'"
expect "no service was set up" gone /etc/systemd/system/node-runner.service
expect "update waits for the install to finish" not "$nr" update

step "an install that is stopped ends its downloads too"
# a mirror that accepts connections and never answers
systemd-socket-activate --accept -l 127.0.0.1:8099 sleep 600 >/dev/null 2>&1 &
listeners+=("$!")
sleep 0.5
bash "$script" install --url https://github.com/example/one --mirror http://127.0.0.1:8099/ubuntu/ \
  --runner-tarball "$work/runner.tgz" --token-stdin --yes <<<"$token1" >"$work/hup.log" 2>&1 &
installer=$!
wait_for 120 "debootstrap is downloading" pgrep -f 'debootstrap --variant'
kill -HUP "$installer"
wait "$installer"
expect "the stopped install fails" test "$?" -ne 0
expect "it says how to go on" grep -q 'run the install command again' "$work/hup.log"
wait_for 10 "debootstrap and its downloads ended with it" not pgrep -f '127.0.0.1:8099/ubuntu'

step "install with the stand-in runner (packages: $packages)"
disk=8
[[ $packages == base ]] && disk=none
heard=$(listening)
printf '%s\n' "$token1" | bash "$script" install --url https://github.com/example/one --labels heavy,big --cpus 2 \
  --memory 3 --disk "$disk" --packages "$packages" --runner-tarball "$work/runner.tgz" --token-stdin --yes 2>&1 |
  tee "$work/install.log"
expect "install succeeds" eq "${PIPESTATUS[1]}" 0
expect "install picked up where the stopped one ended" grep -q 'picks up where it stopped' "$work/install.log"
expect "install reports the runner waiting for jobs" grep -q 'waiting for jobs' "$work/install.log"
expect "install showed what it downloads" grep -q 'packages to download' "$work/install.log"
expect "install showed the progress of the packages" grep -q '% installed' "$work/install.log"
expect "install said how long it took" grep -q 'Done in [0-9]* min' "$work/install.log"
expect "jobs get IPv4 only, like on GitHub's hosted runners" grep -q 'ok    IPv4 only' "$work/install.log"
expect "the check run by install passed" not grep -q 'FAIL' "$work/install.log"
expect "the service is active" systemctl is-active --quiet node-runner
expect "the service starts at boot" systemctl is-enabled --quiet node-runner
expect "the runner listens once" listening_since "$heard" 1
expect "a second install is refused" not bash "$script" install --yes

step "isolation, from inside the container"
expect "node-runner check passes" "$nr" check
expect "jobs see 2 CPUs" eq "$(in_job nproc)" 2
expect "jobs see a 3 GB memory limit" eq "$(in_job 'cat /sys/fs/cgroup/memory.max')" $((3 * 1024 * 1024 * 1024))
expect "jobs run as uid 1001 in the container" eq "$(in_job 'id -u')" 1001
expect "a job sees only its own user's processes" eq "$(in_job 'for p in /proc/[0-9]*; do stat -c %u "$p"; done 2>/dev/null | sort -u')" 1001
leader=$(machinectl show node-runner --property=Leader --value)
proc_mount=$(awk '$5 == "/proc" && $(NF - 2) == "proc" { m = $6 " " $NF } END { print m }' "/proc/$leader/mountinfo")
expect "the container's /proc hides other users' processes and is still nosuid, nodev and noexec ($proc_mount)" \
  bash -c '[[ ,$1, == *,nosuid,* && ,$1, == *,nodev,* && ,$1, == *,noexec,* && ,$2, == *,hidepid=invisible,* ]]' _ \
  "${proc_mount% *}" "${proc_mount#* }"
host_uid=$(stat -c %u "/proc/$leader")
expect "the container's processes are an unprivileged uid range on this machine ($host_uid)" test "$host_uid" -ge 65536
start_pid=$(pgrep -P "$leader" | head -n 1)
expect "the start script keeps only CAP_SETUID, CAP_SETGID, CAP_SETPCAP and CAP_KILL" \
  eq "$(sed -n 's/^CapEff:[[:space:]]*//p' "/proc/$start_pid/status")" 00000000000001e0
expect "the runner's processes have none" \
  eq "$(for p in $(pgrep -P "$start_pid"); do sed -n 's/^CapBnd:[[:space:]]*//p' "/proc/$p/status"; done | sort -u)" 0000000000000000
expect "jobs reach the internet over HTTPS" in_job 'curl -fsS -o /dev/null --max-time 20 https://github.com'
expect "sudo does not exist in the container" not in_job 'command -v sudo'
expect "setuid programs do not elevate" not in_job 'su -c true root </dev/null'

if [[ $packages == ci ]]; then
  step "the ci package set has what Tauri apps and OCR jobs build with"
  expect "pkg-config finds WebKitGTK 4.1, JavaScriptCore 4.1, libsoup 3, librsvg and the Ayatana indicator" \
    in_job 'pkg-config --exists webkit2gtk-4.1 javascriptcoregtk-4.1 libsoup-3.0 librsvg-2.0 ayatana-appindicator3-0.1'
  expect "xvfb-run and xauth are there" in_job 'command -v xvfb-run && command -v xauth'
  expect "Tesseract reads Russian" in_job 'tesseract --list-langs 2>&1 | grep -qx rus'
fi

step "the token was used once and stored nowhere"
log=$runners/example-one/.config-log
expect "config.sh got the token through its environment" grep -qx 'token-in-environment: yes' "$log"
expect "config.sh ran as the runner user" grep -qx 'uid: 1001' "$log"
expect "the runner's directory and home are its user's alone" \
  eq "$(stat -c '%u %a' "$runners/example-one" "$rootfs/home/runner" | tr '\n' ' ')" "1001 700 1001 700 "
expect "config.sh got the labels, node-runner's own first" grep -q -- '--labels node-runner,heavy,big' "$log"
expect "the token is not in config.sh's arguments" not grep -qF "$token1" "$log"
expect "the token is in no file of node-runner's" nowhere "$token1" /etc/node-runner /var/lib/node-runner /usr/local/sbin/node-runner /usr/local/lib/node-runner /run/node-runner /etc/systemd/system/node-runner.service
expect "the token is not in the journal" not bash -c "journalctl --no-pager -o cat | grep -qF '$token1'"
expect "the token is in no process's environment" not bash -c "grep -lF '$token1' /proc/[0-9]*/environ 2>/dev/null | grep -q ."

step "the job hooks record each job and empty its checkout"
history=$runners/example-one/_history/jobs.jsonl
echo 1 >"$runners/example-one/job"
wait_for 30 "the first job is recorded" test -s "$history"
cpu_ms=$(sed -n '1s/.*"cpuMs":\([0-9]*\).*/\1/p' "$history")
expect "its CPU time was measured (${cpu_ms:-none} ms)" test "${cpu_ms:-0}" -ge 500
expect "the installer it built was recorded" grep -q '"name":"example-setup.exe","bytes":1000000' "$history"
expect "the checkout was emptied" eq "$(find "$runners/example-one/_work/example/example" -mindepth 1 | wc -l)" 0
expect "what the job left in /tmp went with it" eq "$(find "$rootfs/tmp" -maxdepth 1 -name 'example-*' | wc -l)" 0
expect "what the runner made there before the job stays" test -n "$(find "$rootfs/tmp" -maxdepth 1 -name 'fake-runner-listener-*')"
# the hooks run before the job reports its result to GitHub; the runner is busy until then
wait_for 10 "status shows the runner idle once the job has reported" bash -c "'$nr' status | grep -q 'online, idle'"
expect "status shows the job" bash -c "'$nr' status | grep -q '1 jobs done here'"

step "limits change while the container runs"
invocation=$(systemctl show node-runner --property=InvocationID --value)
expect "set --cpus 1 --memory 2 succeeds" "$nr" set --cpus 1 --memory 2
expect "the container was not restarted" eq "$(systemctl show node-runner --property=InvocationID --value)" "$invocation"
expect "jobs see 1 CPU" eq "$(in_job nproc)" 1
expect "jobs see a 2 GB memory limit" eq "$(in_job 'cat /sys/fs/cgroup/memory.max')" $((2 * 1024 * 1024 * 1024))
expect "the unit keeps the limits for the next start" grep -qx 'MemoryMax=2G' /etc/systemd/system/node-runner.service
expect "node-runner check still passes" "$nr" check

step "pause lets a running job finish and takes no new one meanwhile"
done_before=$(said 'fake runner: job done') failed_before=$(said 'fake runner: job failed')
echo 15 >"$runners/example-one/job"
wait_for 20 "a job is running" running_job
started=$(date +%s)
"$nr" pause >"$work/pause.log" 2>&1 &
pauser=$!
sleep 3
# another job waits in the queue, as on a busy repository: it must not keep the pause waiting
echo 1 >"$runners/example-one/job"
wait "$pauser"
expect "pause succeeds" eq "$?" 0
waited=$(($(date +%s) - started))
cat "$work/pause.log"
expect "pause said it lets the job finish" grep -q 'A job is running' "$work/pause.log"
expect "pause waited for the job (${waited}s)" test "$waited" -ge 5
expect "the job queued meanwhile was not taken" test -f "$runners/example-one/job"
expect "the running job ended as a success" eq "$(said 'fake runner: job done')" $((done_before + 1))
expect "no job failed" eq "$(said 'fake runner: job failed')" "$failed_before"
expect "the service is stopped" not systemctl is-active --quiet node-runner
expect "the service does not start at boot" not systemctl is-enabled --quiet node-runner
expect "the job finished and was recorded" eq "$(wc -l <"$history")" 2
expect "pasta stopped with the container" eq "$(pasta_count)" 0

step "resume"
heard=$(listening)
expect "resume succeeds" "$nr" resume
expect "the service is active again" systemctl is-active --quiet node-runner
expect "the service starts at boot again" systemctl is-enabled --quiet node-runner
wait_for 60 "the runner listens again" listening_since "$heard" 1
wait_for 30 "the job queued during the pause runs now" test ! -f "$runners/example-one/job"
wait_for 30 "and is recorded" recorded 3

step "a pause stopped while it waits leaves the node taking jobs"
echo 10 >"$runners/example-one/job"
wait_for 20 "a job is running" running_job
"$nr" pause >"$work/pause-stopped.log" 2>&1 &
pauser=$!
sleep 3
kill -TERM "$pauser"
wait "$pauser"
expect "the stopped pause fails" test "$?" -ne 0
expect "it says the node goes on taking jobs" grep -q 'takes jobs again' "$work/pause-stopped.log"
wait_for 30 "the job finished" not bash -c "'$nr' status | grep -q 'running a job'"
expect "the service is still active" systemctl is-active --quiet node-runner
expect "it still starts at boot" systemctl is-enabled --quiet node-runner
echo 1 >"$runners/example-one/job"
wait_for 30 "the next job is taken" test ! -f "$runners/example-one/job"
wait_for 30 "and finishes" not bash -c "'$nr' status | grep -q 'running a job'"

step "a job the runner takes as it stops is stopped too, and pause says so"
# a job that fails to start leaves no result line in its log, so the runner cannot be stopped before it reports;
# the job queued behind it is taken at once
failed_before=$(said 'job failed: The runner has received a shutdown signal')
echo 3 quiet >"$runners/example-one/job"
wait_for 20 "a job is running" running_job
"$nr" pause >"$work/pause-took.log" 2>&1 &
pauser=$!
sleep 1
echo 60 >"$runners/example-one/job"
wait "$pauser"
expect "pause succeeds" eq "$?" 0
cat "$work/pause-took.log"
expect "the queued job was taken" not test -f "$runners/example-one/job"
expect "it was stopped: GitHub shows it failed" eq "$(said 'job failed: The runner has received a shutdown signal')" $((failed_before + 1))
expect "pause says it needs a re-run" grep -q 'took another job as it stopped.*re-run it' "$work/pause-took.log"
heard=$(listening)
expect "resume succeeds" "$nr" resume
wait_for 60 "the runner listens again" listening_since "$heard" 1

step "pause --now stops a running job at once, and GitHub shows it failed"
failed_before=$(said 'job failed: The runner has received a shutdown signal')
echo 120 >"$runners/example-one/job"
wait_for 20 "a job is running" running_job
started=$(date +%s)
expect "pause --now succeeds" "$nr" pause --now
waited=$(($(date +%s) - started))
expect "it did not wait for the job (${waited}s)" test "$waited" -lt 60
expect "the listener was told to stop, and stopped the job" \
  eq "$(said 'job failed: The runner has received a shutdown signal')" $((failed_before + 1))
heard=$(listening)
expect "resume succeeds" "$nr" resume
wait_for 60 "the runner listens again" listening_since "$heard" 1

step "a failed runner restarts the container"
heard=$(listening)
echo 3 >"$runners/example-one/exit-code"
wait_for 60 "systemd restarted the container" bash -c "(( \$(systemctl show node-runner --property=NRestarts --value) >= 1 ))"
wait_for 90 "the runner listens after the restart" listening_since "$heard" 1
expect "one pasta serves the container" eq "$(pasta_count)" 1
expect "node-runner check passes after the restart" "$nr" check

step "a restart of the service (as after a reboot)"
heard=$(listening)
expect "systemctl restart succeeds" systemctl restart node-runner
wait_for 90 "the runner listens" listening_since "$heard" 1
expect "one pasta serves the container" eq "$(pasta_count)" 1
expect "the limits survived" eq "$(in_job nproc)" 1

step "a proxy on this machine's loopback"
systemd-socket-activate --accept -l 127.0.0.1:3128 /bin/true >/dev/null 2>&1 &
listeners+=("$!")
systemd-socket-activate --accept -l 127.0.0.1:3129 /bin/true >/dev/null 2>&1 &
listeners+=("$!")
sleep 0.5
expect "set --proxy succeeds" "$nr" set --proxy http://127.0.0.1:3128 --now
wait_for 60 "the container is back" systemctl is-active --quiet node-runner
expect "the runner's environment has the proxy" grep -qx 'https_proxy=http://127.0.0.1:3128' "$runners/example-one/.env"
wait_for 30 "jobs reach the proxy's port" reachable 127.0.0.1 3128
expect "jobs still cannot reach another port on this machine's loopback" not reachable 127.0.0.1 3129
expect "set --proxy none succeeds" "$nr" set --proxy none --now
wait_for 60 "the container is back" systemctl is-active --quiet node-runner
expect "the runner's environment has no proxy" not grep -qi 'proxy' "$runners/example-one/.env"
expect "the proxy's port is out of reach again" not reachable 127.0.0.1 3128

step "a second registration: a user of its own"
heard=$(listening)
token2=$(token)
printf '%s\n' "$token2" | "$nr" register --url https://github.com/example/two --labels heavy --runner-tarball "$work/runner.tgz" --token-stdin
expect "register succeeds" eq "${PIPESTATUS[1]}" 0
wait_for 90 "both runners listen" listening_since "$heard" 2
expect "status lists both" eq "$("$nr" status | grep -c 'runner   ')" 2
expect "the second token is stored nowhere" nowhere "$token2" /etc/node-runner /var/lib/node-runner /run/node-runner
expect "config.sh of the second ran as its own user" grep -qx 'uid: 1002' "$runners/example-two/.config-log"
expect "its directory and home are its user's alone" \
  eq "$(stat -c '%u %a' "$runners/example-two" "$rootfs/home/runner2" | tr '\n' ' ')" "1002 700 1002 700 "
expect "status says which user each runner runs as" \
  eq "$("$nr" status | grep -oE 'runs as runner[0-9]*' | tr '\n' ' ')" "runs as runner runs as runner2 "
expect "node-runner check passes, each runner on its own" "$nr" check
expect "the second runner's jobs run as its user" eq "$("$nr" shell --runner example-two -c 'id -un')" runner2
expect "they cannot read the first runner's files" not "$nr" shell --runner example-two -c 'ls -A /opt/actions-runner/example-one'
expect "nor its home" not "$nr" shell --runner example-two -c 'ls -A /home/runner'
expect "nor see its processes" not "$nr" shell --runner example-two -c \
  'for p in /proc/[0-9]*; do [ "$(stat -c %u "$p" 2>/dev/null)" = 1001 ] && exit 0; done; exit 1'

step "one job at a time on the node: a job of the other runner waits for it"
# both run in the node's one container, so its limits hold for the two together
mem_bytes=$(($(sed -n 's/^MEMORY_GB=//p' /etc/node-runner/node.conf) * 1024 * 1024 * 1024))
whole_before=$(said "job started, memory.max $mem_bytes")
waits_before=$(said 'node-runner: this node runs one job at a time') waited_before=$(said 'this job waited')
rm -f "$runners/example-one/steps.log" "$runners/example-two/steps.log"
echo 8 >"$runners/example-one/job"
wait_for 20 "the first runner's job runs its steps" test -s "$runners/example-one/steps.log"
echo 4 >"$runners/example-two/job"
wait_for 20 "both runners took their job" workers 2
wait_for 10 "the second job waits" test -e "$runners/example-two/_history/waiting"
expect "its log says why" eq "$(said 'node-runner: this node runs one job at a time')" $((waits_before + 1))
expect "status says it waits" bash -c "'$nr' status | grep -q 'runs as runner2; its job waits for the node'"
expect "and that the first runs one" bash -c "'$nr' status | grep -q 'runs as runner; running a job'"
expect "both jobs run in the service's cgroup, under its limits" workers_in_service_cgroup
expect "the service's memory limit is the node's" eq "$(systemctl show node-runner --property=MemoryMax --value)" "$mem_bytes"
wait_for 60 "both jobs finish" workers 0
expect "the second job began its steps only once the first had ended" \
  ordered "$runners/example-one/steps.log" "$runners/example-two/steps.log"
expect "its log says how long it waited" eq "$(said 'this job waited')" $((waited_before + 1))
expect "it is no longer marked as waiting" test ! -e "$runners/example-two/_history/waiting"
expect "each job saw all of the node's memory" eq "$(said "job started, memory.max $mem_bytes")" $((whole_before + 2))
wait_for 5 "no job holds the node's lock once both have ended" in_job 'flock -n /run/node-runner/job.lock true'

step "an upgrade gives each runner of a node set up before 0.7.0 a user of its own"
# the layout node-runner 0.6.0 left: the runners' files all the runner user's, and the container's setup older than
# this node-runner
expect "pause succeeds" "$nr" pause
chown -R 1001:1001 "$runners/example-two"
chown 1001:1001 "$runners"
chmod 755 "$runners/example-one" "$runners/example-two"
expect "(0.6.0 had no user for the second runner)" chroot "$rootfs" userdel --remove runner2
sed -i 's/^UPKEEP=.*/UPKEEP=4/' /etc/node-runner/node.conf
expect "register waits for the upgrade" not bash -c "printf '%s\n' '$(token)' |
  '$nr' register --url https://github.com/example/three --runner-tarball '$work/runner.tgz' --token-stdin"
expect "upgrade succeeds" "$nr" upgrade
expect "the first runner keeps its user" eq "$(stat -c '%u %a' "$runners/example-one")" "1001 700"
expect "the second gets one of its own" eq "$(stat -c '%u %a' "$runners/example-two" "$rootfs/home/runner2" | tr '\n' ' ')" "1002 700 1002 700 "
expect "with every file of the second runner's" eq "$(find "$runners/example-two" ! -uid 1002 | wc -l)" 0
expect "the runners' directories are root's" eq "$(stat -c '%u %a' "$runners")" "0 755"
heard=$(listening)
expect "resume succeeds" "$nr" resume
wait_for 90 "both runners listen" listening_since "$heard" 2
expect "node-runner check passes, each runner on its own" "$nr" check

step "unregister one"
heard=$(listening)
printf '%s\n' "$(token)" | "$nr" unregister example-two --token-stdin
expect "unregister succeeds" eq "${PIPESTATUS[1]}" 0
expect "its directory is gone" test ! -e "$runners/example-two"
expect "its configuration is gone" test ! -e /etc/node-runner/runners/example-two.conf
expect "its user is gone, with its home" not grep -q '^runner2:' "$rootfs/etc/passwd" "$rootfs/etc/group"
expect "its home is gone" test ! -e "$rootfs/home/runner2"
wait_for 90 "the other runner listens" listening_since "$heard" 1
expect "status lists one runner" eq "$("$nr" status | grep -c 'runner   ')" 1

step "upgrade runs the setup again"
expect "systemd lists a failed planned service, its file gone" failed_planned_service
heard=$(listening)
expect "upgrade succeeds" "$nr" upgrade
expect "it cleared the failed planned service" not systemctl is-failed --quiet node-runner-planned.service
wait_for 90 "the runner listens after the upgrade" listening_since "$heard" 1
expect "node-runner check passes after the upgrade" "$nr" check
expect "the history survived" test "$(wc -l <"$history")" -ge 2

step "upgrade keeps a paused node paused"
expect "pause succeeds" "$nr" pause
expect "upgrade succeeds" "$nr" upgrade
expect "the service is still stopped" not systemctl is-active --quiet node-runner
expect "it still does not start at boot" not systemctl is-enabled --quiet node-runner
heard=$(listening)
expect "resume succeeds" "$nr" resume
wait_for 90 "the runner listens again" listening_since "$heard" 1

step "more memory applies during a job; less is planned for when it has finished"
done_before=$(said 'fake runner: job done') failed_before=$(said 'fake runner: job failed')
started_before=$(said 'fake runner: job started')
echo 12 >"$runners/example-one/job"
wait_for 20 "a job is running" running_job
started=$(date +%s)
expect "set --memory 3 succeeds" "$nr" set --memory 3
expect "more memory did not wait for the job ($(($(date +%s) - started))s)" bash -c "'$nr' status | grep -q 'running a job'"
expect "the job sees 3 GB at once" eq "$(in_job 'cat /sys/fs/cgroup/memory.max')" $((3 * 1024 * 1024 * 1024))
started=$(date +%s)
"$nr" set --memory 2 >"$work/lower.log" 2>&1
code=$? waited=$(($(date +%s) - started))
cat "$work/lower.log"
expect "set --memory 2 succeeds" eq "$code" 0
expect "it did not wait for the job (${waited}s)" test "$waited" -lt 5
expect "it says why the change waits for the job" grep -q 'less memory could get it killed' "$work/lower.log"
expect "and how to call it off" grep -q 'set --cancel' "$work/lower.log"
expect "status shows the planned change" bash -c "'$nr' status | grep -q 'planned  memory 3 GB to 2 GB'"
expect "the job still has 3 GB" eq "$(in_job 'cat /sys/fs/cgroup/memory.max')" $((3 * 1024 * 1024 * 1024))
# another job waits in the queue: it must run after the change, with 2 GB
echo 1 >"$runners/example-one/job"
"$nr" set --cpus 2 >"$work/refused.log" 2>&1
expect "another set is refused meanwhile" test "$?" -ne 0
"$nr" pause >>"$work/refused.log" 2>&1
expect "so is pause" test "$?" -ne 0
expect "they say how to call the change off" eq "$(grep -c 'set --cancel' "$work/refused.log")" 2
heard=$(listening)
wait_for 60 "the change was made once the job had finished" gone /etc/node-runner/planned.conf
expect "the running job ended as a success" test "$(said 'fake runner: job done')" -ge $((done_before + 1))
expect "no job failed" eq "$(said 'fake runner: job failed')" "$failed_before"
expect "the unit keeps 2 GB for the next start" grep -qx 'MemoryMax=2G' /etc/systemd/system/node-runner.service
# (the service removes its own unit right after the change file, once systemctl has disabled it)
wait_for 10 "the planned service is gone" gone /etc/systemd/system/node-runner-planned.service
wait_for 60 "the runner listens again" listening_since "$heard" 1
wait_for 30 "the job queued meanwhile runs now" jobs_started $((started_before + 2))
expect "it got 2 GB: it ran after the change" bash -c "journalctl -u node-runner -o cat --no-pager | grep 'fake runner: job started' | tail -n 1 | grep -q 'memory.max $((2 * 1024 * 1024 * 1024))$'"
expect "jobs see 2 GB" eq "$(in_job 'cat /sys/fs/cgroup/memory.max')" $((2 * 1024 * 1024 * 1024))
wait_for 30 "and it finishes" not bash -c "'$nr' status | grep -q 'running a job'"

step "a change planned for after the running job can be called off"
echo 8 >"$runners/example-one/job"
wait_for 20 "a job is running" running_job
before=$(invocation)
expect "set --cpus 2 --after-job succeeds" "$nr" set --cpus 2 --after-job
expect "status shows the planned change" bash -c "'$nr' status | grep -q 'planned  CPUs'"
expect "jobs still see 1 CPU" eq "$(in_job nproc)" 1
sleep 3
expect "set --cancel succeeds" "$nr" set --cancel
expect "status shows no planned change" not bash -c "'$nr' status | grep -q planned"
# (a stopped planned service that systemd listed as failed would keep the machine "degraded")
expect "the planned service it stopped did not fail" not systemctl is-failed --quiet node-runner-planned.service
expect "the planned service is gone" gone /etc/node-runner/planned.conf /etc/systemd/system/node-runner-planned.service
echo 1 >"$runners/example-one/job"
wait_for 30 "the job queued after it is taken once the running one has finished" test ! -f "$runners/example-one/job"
expect "the container was not restarted" eq "$(invocation)" "$before"
expect "jobs still see 1 CPU" eq "$(in_job nproc)" 1
wait_for 30 "and it finishes" not bash -c "'$nr' status | grep -q 'running a job'"
"$nr" set --memory 3 --after-job >"$work/now.log" 2>&1
expect "set --after-job without a running job succeeds" test "$?" -eq 0
expect "it makes the change at once" eq "$(in_job 'cat /sys/fs/cgroup/memory.max')" $((3 * 1024 * 1024 * 1024))
expect "and says so" grep -q 'No job is running, so the change is made now' "$work/now.log"

step "the container's disk"
if [[ $disk == none ]]; then
  expect "status says the disk has no cap" bash -c "'$nr' status | grep -q 'disk     .*, no cap'"
  expect "the container's files are a directory" not mountpoint -q "$rootfs"
  # a first cap stops the container, so it waits for the running job: what a busy node installed before caps gets
  done_before=$(said 'fake runner: job done') failed_before=$(said 'fake runner: job failed')
  echo 8 >"$runners/example-one/job"
  wait_for 20 "a job is running" running_job
  before=$(invocation) heard=$(listening)
  "$nr" set --disk 8 >"$work/disk.log" 2>&1
  code=$?
  cat "$work/disk.log"
  expect "set --disk 8 succeeds" eq "$code" 0
  expect "it says why the change waits for the job" grep -q 'the container stops while its disk changes' "$work/disk.log"
  expect "status shows the planned change" bash -c "'$nr' status | grep -q 'planned  disk no cap to 8 GB'"
  wait_for 120 "the change was made once the job had finished" gone /etc/node-runner/planned.conf
  expect "the job ended as a success" test "$(said 'fake runner: job done')" -ge $((done_before + 1))
  expect "no job failed" eq "$(said 'fake runner: job failed')" "$failed_before"
  expect "the planned service moved the files into a disk of their own" \
    bash -c "journalctl -u node-runner-planned -o cat --no-pager | grep -q \"Moving the container's files\""
  expect "the planned service did not fail" not systemctl is-failed --quiet node-runner-planned.service
  wait_for 90 "the runner listens again" listening_since "$heard" 1
  expect "the container stopped for it" test "$(invocation)" != "$before"
  expect "nothing is left of the directory" gone /var/lib/node-runner/rootfs.directory
  expect "the history moved with it" test "$(wc -l <"$history")" -ge 2
else
  expect "install made the disk" grep -q 'on a disk of 8 GB' "$work/install.log"
fi
expect "the container's files are on their disk" mountpoint -q "$rootfs"
expect "jobs see an 8 GB disk" eq "$(disk_in_job)" 8
expect "status shows the disk" bash -c "'$nr' status | grep -q 'disk     [0-9]* GB used of 8 GB'"
# (written out first: until then the container's writes wait in memory, and the image does not show them yet)
sync
used_mb=$(df -BM --output=used "$rootfs" | tail -n 1 | tr -dc 0-9)
expect "the image takes what the container holds ($used_mb MB) and little more: $(allocated) MB" allocated_below $((used_mb + 600))
expect "node-runner check passes" "$nr" check
in_job 'fallocate -l 20G /var/tmp/big 2>&1; rm -f /var/tmp/big' >"$work/fill.log"
cat "$work/fill.log"
expect "a job cannot take more than the disk" grep -q 'No space left on device' "$work/fill.log"
held=$(allocated)
expect "a job writes 1 GB" in_job 'head -c 1G /dev/zero >/var/tmp/one && sync'
wait_for 30 "the image grew by it ($held MB before)" not allocated_below $((held + 900))
expect "the job deletes it" in_job 'rm /var/tmp/one && sync'
wait_for 30 "this machine's disk gets the space back" allocated_below $((held + 200))

before=$(invocation)
expect "set --disk 10 succeeds" "$nr" set --disk 10
expect "the container was not restarted" eq "$(invocation)" "$before"
expect "jobs see a 10 GB disk at once" eq "$(disk_in_job)" 10
"$nr" set --disk 100000 >"$work/too-big.log" 2>&1
expect "a disk larger than this machine's is refused" test "$?" -ne 0
expect "it says how large it can be" grep -q 'at most [0-9]* GB, as 10 GB stay free' "$work/too-big.log"
"$nr" set --disk none >"$work/none.log" 2>&1
expect "taking the cap away is refused" test "$?" -ne 0

# the container is stopped and its disk unmounted, as after a reboot
systemctl stop node-runner
expect "status says the node is stopped, and how to start it again" \
  bash -c "'$nr' status | grep -A 1 'state    .*stopped' | grep -q 'start it again: sudo node-runner resume'"
systemctl stop "$mount_unit"
expect "the disk is unmounted" not mountpoint -q "$rootfs"
heard=$(listening)
expect "the service starts" systemctl start node-runner
expect "its disk was mounted for it" mountpoint -q "$rootfs"
wait_for 90 "the runner listens again" listening_since "$heard" 1

step "a smaller disk waits for the running job, however long it runs"
done_before=$(said 'fake runner: job done') failed_before=$(said 'fake runner: job failed')
# Longer than systemd's default start timeout (90 s) after the plan, as real jobs run: 0.5.0's planned service was
# killed then, as it removed itself, before it started the runner again
echo 100 >"$runners/example-one/job"
wait_for 20 "a job is running" running_job
heard=$(listening)
"$nr" set --disk 9 >"$work/shrink.log" 2>&1
code=$? planned_at=$(date +%s)
cat "$work/shrink.log"
expect "set --disk 9 succeeds" eq "$code" 0
expect "it says why the change waits for the job" grep -q 'the container stops while its disk changes' "$work/shrink.log"
expect "status shows the planned change" bash -c "'$nr' status | grep -q 'planned  disk 10 GB to 9 GB'"
expect "the job still sees 10 GB" eq "$(disk_in_job)" 10
wait_for 180 "the change was made once the job had finished" gone /etc/node-runner/planned.conf
waited=$(($(date +%s) - planned_at))
expect "it waited longer than systemd's default start timeout (${waited}s)" test "$waited" -gt 90
expect "the job ended as a success" test "$(said 'fake runner: job done')" -ge $((done_before + 1))
expect "no job failed" eq "$(said 'fake runner: job failed')" "$failed_before"
wait_for 90 "the runner listens again" listening_since "$heard" 1
expect "the planned service did not fail" not systemctl is-failed --quiet node-runner-planned.service
expect "jobs see a 9 GB disk" eq "$(disk_in_job)" 9
expect "node-runner check passes" "$nr" check

step "one command changes the node at a time"
flock /run/node-runner.lock sleep 6 &
locker=$!
sleep 1
started=$(date +%s)
"$nr" set --memory 3 >"$work/locked.log" 2>&1
waited=$(($(date +%s) - started))
expect "set said it waits for the other command" grep -q 'Another node-runner command' "$work/locked.log"
expect "and which one" grep -q 'sleep 6' "$work/locked.log"
expect "set waited for it (${waited}s)" test "$waited" -ge 3
wait "$locker"

step "reports to a monitor: on only once it accepts one, with a key kept for root only"
# a stand-in monitor on this machine's loopback, with a certificate this machine trusts (tests/fake-monitor.sh); jq
# reads the reports
command -v socat >/dev/null && command -v jq >/dev/null || { apt-get update -qq && apt-get install -y -qq socat jq >/dev/null; }
mkdir -p "$monitor"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=127.0.0.1 -addext subjectAltName=IP:127.0.0.1 \
  -keyout "$monitor/key.pem" -out "$monitor/cert.pem" 2>/dev/null
cp "$monitor/cert.pem" "$test_ca"
update-ca-certificates >/dev/null 2>&1
socat "OPENSSL-LISTEN:18443,bind=127.0.0.1,reuseaddr,fork,cert=$monitor/cert.pem,key=$monitor/key.pem,verify=0" \
  "EXEC:bash $here/fake-monitor.sh $monitor" 2>>"$work/socat.log" &
listeners+=("$!")
wait_for 10 "the stand-in monitor listens" bash -c 'exec 3<>/dev/tcp/127.0.0.1/18443'
url=https://127.0.0.1:18443/api/nodes/report
id=0123456789abcdef.access
key=cfast_$(tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 48)
name=$(sed -n 's/^NAME=//p' /etc/node-runner/runners/example-one.conf)
upkeep=$(sed -n 's/^readonly UPKEEP=//p' "$nr")
expect "the key on the command line is refused" not "$nr" set --report "$url" --report-key "$key"
echo 401 >"$monitor/status"
printf '%s\n' "$key" | "$nr" set --report "$url" --report-id "$id" --report-key-stdin >"$work/refused.log" 2>&1
code=${PIPESTATUS[1]}
cat "$work/refused.log"
expect "set --report fails when the monitor refuses the first report" eq "$code" 1
expect "it says how the monitor answered" grep -q 'refused (HTTP 401)' "$work/refused.log"
expect "and not the key" not grep -qF -- "$key" "$work/refused.log"
expect "nothing was changed" gone /etc/node-runner/report.key /etc/systemd/system/node-runner-report.timer /var/lib/node-runner/report
expect "the address was not kept" grep -qx 'REPORT_URL=' /etc/node-runner/node.conf
echo '{"error":"not_linked"}' >"$monitor/answer"
echo 403 >"$monitor/status"
printf '%s\n' "$key" | "$nr" set --report "$url" --report-id "$id" --report-key-stdin >"$work/unlinked.log" 2>&1
code=${PIPESTATUS[1]}
cat "$work/unlinked.log"
expect "a key that no one has linked yet is refused as well" eq "$code" 1
expect "it gives the monitor's reason" grep -q "report for $name: refused (HTTP 403: not_linked)" "$work/unlinked.log"
expect "and what to do about it" grep -qF "link this key's Client ID to $name" "$work/unlinked.log"
expect "again nothing was changed" gone /etc/node-runner/report.key /var/lib/node-runner/report
rm -f "$monitor/status" "$monitor/answer"
printf '%s\n' "$key" | "$nr" set --report "$url" --report-id "$id" --report-key-stdin >"$work/report.log" 2>&1
code=${PIPESTATUS[1]}
cat "$work/report.log"
expect "set --report succeeds once the monitor accepts the first report" eq "$code" 0
expect "it does not show the key" not grep -qF -- "$key" "$work/report.log"
expect "the report carries the service token's id" grep -qxF "CF-Access-Client-Id: $id" "$(last_request).headers"
expect "and its secret, the key" grep -qxF "CF-Access-Client-Secret: $key" "$(last_request).headers"
expect "it is JSON" grep -qix 'content-type: application/json' "$(last_request).headers"
expect "it names the runner, says what the node does and gives its limits" body_has --arg name "$name" \
  --arg client "$(version_of "$nr")" --argjson cpus "$(sed -n 's/^CPUS=//p' /etc/node-runner/node.conf)" \
  --argjson memory "$(sed -n 's/^MEMORY_GB=//p' /etc/node-runner/node.conf)" \
  --argjson disk "$(sed -n 's/^DISK_GB=//p' /etc/node-runner/node.conf)" \
  '.name == $name and .phase == "online" and .working == false and .agent == "node-runner" and .client == $client and
   .cpus == $cpus and .memoryGb == $memory and .diskGb == $disk and .faults == []'
expect "the key is kept for root only" eq "$(stat -c '%a %U' /etc/node-runner/report.key)" '600 root'
expect "the key is in no other file" eq "$(grep -rlF -D skip --exclude=netns -- "$key" /etc /run /usr/local/sbin /usr/local/lib/node-runner /var/lib/node-runner 2>/dev/null)" /etc/node-runner/report.key
expect "the key is not in the journal" not bash -c "journalctl --no-pager -o cat | grep -qF -- '$key'"
# every process's arguments and environment, sampled while reports go one after another, each answered a second late
# so that curl is caught sending one
echo 1 >"$monitor/delay"
(for _ in $(seq 1 100); do
  cat /proc/[0-9]*/cmdline /proc/[0-9]*/environ 2>/dev/null | tr '\0' ' '
  echo
  sleep 0.05
done) >"$work/processes.log" &
sampler=$!
while kill -0 "$sampler" 2>/dev/null; do systemctl start node-runner-report.service; done
rm -f "$monitor/delay"
expect "the key was in no process's arguments or environment while reports went" not grep -qF -- "$key" "$work/processes.log"
expect "(curl was seen sending them)" grep -q 'curl .*--header @-' "$work/processes.log"
expect "the report timer starts at boot" systemctl is-enabled --quiet node-runner-report.timer
count=$(requests)
wait_for 40 "the timer sends reports by itself" more_requests "$count"
expect "status says where reports go and how the monitor answered" bash -c "'$nr' status | grep -q 'reports  to $url .*accepted (HTTP 200)'"

step "reports: the faults node-runner finds"
# the runner says it cannot reach GitHub: a fault once that has lasted a minute; the next checks run meanwhile
echo "$(date -u '+%Y-%m-%d %H:%M:%SZ'): Runner connect error: The HTTP request timed out. Retrying until reconnected." >"$runners/example-one/say"
wait_for 10 "the runner says it cannot reach GitHub" test ! -f "$runners/example-one/say"
said_at=$(date +%s)
expect "under a minute that is no fault yet" reported '.faults | all(.kind != "network")'
echo 120000 >"$monitor/shift"
wait_for 20 "a clock two minutes slow needs attention" reported \
  '.faults | any(.kind == "clock" and .cause == "computer" and .level == "attention" and .value <= -119 and .value >= -121 and .fix == "time")'
rm -f "$monitor/shift"
wait_for 20 "and no longer once it is right" reported '.faults | all(.kind != "clock")'
upkeep_was=$(sed -n 's/^UPKEEP=//p' /etc/node-runner/node.conf)
sed -i 's/^UPKEEP=.*/UPKEEP=1/' /etc/node-runner/node.conf
wait_for 20 "an outdated container needs attention" reported --argjson upkeep "$upkeep" \
  '.faults | any(.kind == "outdated" and .cause == "upkeep" and .value == $upkeep and .fix == "restart")'
sed -i "s/^UPKEEP=.*/UPKEEP=$upkeep_was/" /etc/node-runner/node.conf
wait_for 20 "and no longer once it is current" reported '.faults | all(.kind != "outdated")'
in_job 'fallocate -l "$(($(df -BM --output=avail / | tail -n 1 | tr -dc 0-9) - 150))M" /var/tmp/fill'
wait_for 20 "a full disk is down" reported \
  '.faults | any(.kind == "disk" and .cause == "full" and .level == "down" and .value >= 95 and .fix == "resources")'
in_job 'rm -f /var/tmp/fill && sync'
wait_for 20 "and fine again once there is room" reported '.faults | all(.kind != "disk" or .cause != "full")'
left=$((said_at + 75 - $(date +%s)))
((left > 15)) || left=15
wait_for "$left" "a runner that cannot reach GitHub for a minute is down" reported \
  '.faults | any(.kind == "network" and .cause == "connect" and .level == "down" and .fix == "check")'
expect "the report holds none of the runner's words" not body_has '.. | strings | select(test("timed out"))'
echo "$(date -u '+%Y-%m-%d %H:%M:%SZ'): Runner reconnected." >"$runners/example-one/say"
wait_for 20 "and fine again once it has reconnected" reported '.faults | all(.kind != "network")'
echo 'Runner is not configured.' >"$runners/example-one/say"
wait_for 20 "a runner that is not registered is down" reported \
  '.faults | any(.kind == "registration" and .cause == "unconfigured" and .level == "down" and .fix == "setup")'
echo "$(date -u '+%Y-%m-%d %H:%M:%SZ'): Listening for Jobs" >"$runners/example-one/say"
wait_for 20 "and fine again once it listens" reported '.faults | all(.kind != "registration")'

echo 120 >"$runners/example-one/job"
wait_for 20 "a job is running" running_job
wait_for 10 "a report says so" reported '.working == true'
in_job 'head -c 5G /dev/zero | tail >/dev/null' >/dev/null 2>&1
wait_for 20 "a job that ran out of memory needs attention, and is named" reported --arg repo example/one \
  '.faults | any(.kind == "memory" and .cause == "oom" and .count == 1 and .value == 3 and .job.name == "example" and
   .job.repo == $repo and .fix == "resources")'
expect "status shows it" bash -c "'$nr' status | grep -q 'fault    .*attention.*: a job ran out of its 3 GB of memory (job: example)'"
expect "set --memory 4 succeeds" "$nr" set --memory 4
wait_for 20 "the memory fault clears once the memory is above what the job had" reported '.faults | all(.kind != "memory")'
# (a job stopped by a pause earlier in this test may be counted already: the first report reads the last 10 minutes)
cuts=$(jq '[.faults[] | select(.kind == "cutoff") | .count] | add // 0' "$(last_request).body")
expect "pause --now stops the job at once" "$nr" pause --now
wait_for 20 "the job cut off needs attention, and is named" reported --argjson cuts $((cuts + 1)) \
  '.faults | any(.kind == "cutoff" and .cause == "now" and .count == $cuts and .job.name == "example")'
expect "a paused node says so" body_has '.phase == "paused" and .working == false'
heard=$(listening)
expect "resume succeeds" "$nr" resume
wait_for 90 "the runner listens again" listening_since "$heard" 1
systemctl stop node-runner
wait_for 20 "a container stopped behind node-runner's back is offline" reported '.phase == "offline"'
heard=$(listening)
systemctl start node-runner
wait_for 90 "the runner listens again" listening_since "$heard" 1
wait_for 20 "and the node is online" reported '.phase == "online"'

echo '{"error":"wrong_name"}' >"$monitor/answer"
echo 403 >"$monitor/status"
systemctl start node-runner-report.service
systemctl start node-runner-report.service
journalctl -u node-runner-report -o cat --no-pager >"$work/report-journal.log"
expect "the journal says so once, not at every report" eq "$(grep -c "report for $name: refused (HTTP 403: wrong_name)" "$work/report-journal.log")" 1
expect "with what to do about it" grep -qF "link this key's Client ID to $name as well" "$work/report-journal.log"
"$nr" status >"$work/status.log" 2>&1
expect "status says so" grep -q "refused (HTTP 403: wrong_name) for $name" "$work/status.log"
expect "and what to do" grep -qF "link this key's Client ID to $name as well" "$work/status.log"
rm -f "$monitor/answer"
echo 401 >"$monitor/status"
systemctl start node-runner-report.service
expect "another answer is said again" eq "$(journalctl -u node-runner-report -o cat --no-pager | grep -c "report for $name: refused (HTTP 401)")" 1
expect "the monitor's answers are not kept" eq "$(find /var/lib/node-runner/report -name 'answer.*' -o -name 'headers.*' | wc -l)" 0
rm -f "$monitor/status"
systemctl start node-runner-report.service
expect "status says when it accepts reports again" bash -c "'$nr' status | grep -q 'accepted (HTTP 200)'"

step "reports: off, and on again without Cloudflare Access"
expect "set --report off succeeds" "$nr" set --report off
expect "the key, the timer and what the reports remembered are gone" gone /etc/node-runner/report.key \
  /etc/systemd/system/node-runner-report.timer /etc/systemd/system/node-runner-report.service /var/lib/node-runner/report
expect "the address is gone" grep -qx 'REPORT_URL=' /etc/node-runner/node.conf
expect "status says nothing of reports" not bash -c "'$nr' status | grep -q 'reports  '"
printf '%s\n' "$key" | "$nr" set --report "$url" --report-key-stdin >"$work/bearer.log" 2>&1
expect "set --report without an id succeeds" eq "${PIPESTATUS[1]}" 0
expect "the key goes as a bearer token" grep -qxF "Authorization: Bearer $key" "$(last_request).headers"
expect "and no Access header" not grep -qi '^CF-Access' "$(last_request).headers"

step "automatic updates are off until they are turned on"
expect "install set up no update timer" gone /etc/systemd/system/node-runner-update.timer
expect "set --auto-update on succeeds" "$nr" set --auto-update on
expect "the daily timer starts at boot" systemctl is-enabled --quiet node-runner-update.timer
expect "the daily timer is waiting" systemctl is-active --quiet node-runner-update.timer
expect "status says updates are automatic" bash -c "'$nr' status | grep -q 'updates  automatic'"
expect "set --auto-update off succeeds" "$nr" set --auto-update off
expect "the timer is gone" gone /etc/systemd/system/node-runner-update.timer /etc/systemd/system/node-runner-update.service
expect "set --auto-update on succeeds again" "$nr" set --auto-update on

step "update installs only a newer release that matches its checksum"
release "$work/old" 0.0.1
before=$(invocation)
expect "update with an older release succeeds" env NODE_RUNNER_RELEASES="file://$work/old" "$nr" update
expect "node-runner was not replaced" cmp -s "$script" "$nr"
release "$work/tampered" 9.9.9
echo 'echo tampered' >>"$work/tampered/node-runner"
expect "a release that does not match its checksum is refused" not env NODE_RUNNER_RELEASES="file://$work/tampered" "$nr" update
expect "node-runner was not replaced" cmp -s "$script" "$nr"
expect "the container was not restarted" eq "$(invocation)" "$before"

step "the daily timer's service installs a newer release"
release "$work/new" 9.9.9
mkdir -p /etc/systemd/system/node-runner-update.service.d
printf '[Service]\nEnvironment=NODE_RUNNER_RELEASES=file://%s/new\n' "$work" >/etc/systemd/system/node-runner-update.service.d/test.conf
systemctl daemon-reload
heard=$(listening)
expect "the update service succeeds" systemctl start node-runner-update.service
expect "node-runner is the new release" eq "$(version_of "$nr")" 9.9.9
expect "the one before is kept" eq "$(version_of "$nr.previous")" "$(version_of "$script")"
wait_for 90 "the runner listens after the update" listening_since "$heard" 1
expect "node-runner check passes after the update" "$nr" check
before=$(invocation)
expect "update with the same release succeeds" env NODE_RUNNER_RELEASES="file://$work/new" "$nr" update
expect "the container was not restarted" eq "$(invocation)" "$before"

step "an update whose container setup did not finish runs it again"
upkeep=$(sed -n 's/^readonly UPKEEP=//p' "$script")
sed -i 's/^UPKEEP=.*/UPKEEP=0/' /etc/node-runner/node.conf
heard=$(listening)
expect "update succeeds" env NODE_RUNNER_RELEASES="file://$work/new" "$nr" update
expect "the container's setup is current" grep -qx "UPKEEP=$upkeep" /etc/node-runner/node.conf
wait_for 90 "the runner listens again" listening_since "$heard" 1

step "with automatic updates off, the timer's command does nothing"
release "$work/newer" 9.9.10
expect "set --auto-update off succeeds" "$nr" set --auto-update off
expect "update --auto succeeds" env NODE_RUNNER_RELEASES="file://$work/newer" "$nr" update --auto
expect "node-runner was not replaced" eq "$(version_of "$nr")" 9.9.9
expect "set --auto-update on succeeds" "$nr" set --auto-update on

step "uninstall"
expect "systemd lists a failed planned service, its file gone" failed_planned_service
expect "uninstall succeeds" "$nr" uninstall --yes
expect "the service is gone" not systemctl cat node-runner.service
expect "the update timer is gone" not systemctl cat node-runner-update.timer
expect "the report timer is gone" not systemctl cat node-runner-report.timer
expect "the container's disk is unmounted" not mountpoint -q "$rootfs"
expect "its mount is gone" not systemctl is-active --quiet "$mount_unit"
expect "no files are left" gone /var/lib/node-runner /etc/node-runner /usr/local/sbin/node-runner /usr/local/sbin/node-runner.previous \
  /usr/local/lib/node-runner /run/node-runner /etc/systemd/system/node-runner.service /etc/systemd/system/node-runner-update.service \
  /etc/systemd/system/node-runner-update.timer /etc/systemd/system/node-runner-update.service.d \
  /etc/systemd/system/node-runner-planned.service "/etc/systemd/system/$mount_unit" /etc/systemd/system/node-runner-report.service \
  /etc/systemd/system/node-runner-report.timer
expect "no pasta is left" eq "$(pasta_count)" 0
expect "the machine is gone" not machinectl show node-runner
# (systemd forgets units whose files are gone soon after its reload, and failed ones once told to)
wait_for 10 "systemd lists no node-runner unit" no_units

printf '\n\033[32mall end-to-end checks passed\033[0m\n'
