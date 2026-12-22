#!/usr/bin/env bash
# Unit tests for node-runner's pure helpers. Needs only bash and coreutils; runs anywhere, without root.
# The variables set here are read by the node-runner functions under test.
# shellcheck disable=SC2034
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
NODE_RUNNER_LIB=1
# shellcheck source=../node-runner
. "$here/../node-runner"
set +e
# (declared by node-runner; again here, so that ShellCheck reads their keys as keys)
declare -A OPT F

failed=0 passed=0
it() { current=$1; }
eq() {
  if [[ $1 == "$2" ]]; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    printf 'FAIL  %s\n      expected: %q\n      got:      %q\n' "$current" "$2" "$1"
  fi
}
ok() { if "$@"; then eq yes yes; else eq "no ($*)" yes; fi; }
no() { if "$@"; then eq "yes ($*)" no; else eq no no; fi; }

# A 16-core, 32-thread processor as Linux numbers it: core N has CPUs N and N+16
siblings16=$(for c in $(seq 0 15); do
  printf '%s,%s\n%s,%s\n' "$c" $((c + 16)) "$c" $((c + 16))
done)
# A 4-thread virtual machine with 2 cores (0-1, 2-3), and one without SMT
siblings_vm=$'0-1\n0-1\n2-3\n2-3'
siblings_flat=$'0\n1\n2\n3'

it "a URL of a repository or an organization is accepted, anything else is not"
ok valid_url https://github.com/owner/repo
ok valid_url https://github.com/an-org
ok valid_url https://ghe.example.com/owner/repo.name
no valid_url http://github.com/owner/repo
no valid_url https://github.com/owner/repo/extra
no valid_url 'https://github.com/owner/repo;rm -rf /'
no valid_url "https://github.com/owner/re'po"

it "a registration is named after its URL in lowercase"
eq "$(instance_of https://github.com/Owner/My.Repo)" owner-my-repo
eq "$(instance_of https://github.com/an-org)" an-org

it "the runner is named after the machine and ends in -node"
eq "$(runner_name Build_Box.local)" build-box-local-node
eq "$(runner_name '')" linux-node

it "labels are comma separated words; empty is fine"
ok valid_labels ''
ok valid_labels heavy
ok valid_labels heavy,linux-x64.big
no valid_labels 'heavy, big'
no valid_labels 'a,,b'
no valid_labels "heavy'"

it "a token is letters and digits only, so it can never break out of the script that carries it"
ok valid_token AABBCCDDEEFFGGHHIIJJKKLLMM123
no valid_token short
no valid_token "AABBCCDDEEFFGGHHIIJJ'; touch /x"
no valid_token 'AABBCCDDEEFFGGHHIIJJ KKLL'

it "CPU lists expand and compress"
eq "$(expand_cpus 0-2,5,7-8 | tr '\n' ' ')" '0 1 2 5 7 8 '
eq "$(printf '%s\n' 0 1 2 5 7 8 | compress_cpus)" 0-2,5,7-8
eq "$(printf '%s\n' 3 | compress_cpus)" 3
no expand_cpus 3-1
no expand_cpus a
eq "$(count_cpus 0-3,8)" 5

it "cores are listed highest first, with their online CPUs"
eq "$(cores_desc 0-31 "$siblings16" | head -n 2 | tr '\n' '|')" '15 31|14 30|'
eq "$(cores_desc 0-31 "$siblings16" | wc -l | tr -d ' ')" 16
eq "$(cores_desc 0-3 "$siblings_vm" | tr '\n' '|')" '2 3|0 1|'
eq "$(cores_desc 0-2 "$siblings_vm" | tr '\n' '|')" '2|0 1|'

it "8 CPUs on a 16-core, 32-thread machine are 4 whole cores, the highest ones"
eq "$(pick_cpus 8 0-31 "$siblings16")" 12-15,28-31
eq "$(cores_in 12-15,28-31 0-31 "$siblings16")" 4

it "8 cores on the same machine are its upper 8 cores with both threads"
eq "$(pick_cores 8 0-31 "$siblings16")" 8-15,24-31
eq "$(count_cpus "$(pick_cores 8 0-31 "$siblings16")")" 16

it "an odd number of CPUs takes whole cores, then one thread of the next"
eq "$(pick_cpus 3 0-31 "$siblings16")" 14-15,31
eq "$(pick_cpus 3 0-3 "$siblings_vm")" 0,2-3

it "without SMT, CPUs are taken from the top"
eq "$(pick_cpus 2 0-3 "$siblings_flat")" 2-3
eq "$(pick_cores 1 0-3 "$siblings_flat")" 3

it "asking for more CPUs or cores than there are fails"
no pick_cpus 33 0-31 "$siblings16"
no pick_cores 17 0-31 "$siblings16"

it "a proxy URL splits into host and port"
eq "$(proxy_endpoint http://127.0.0.1:7890)" '127.0.0.1 7890'
eq "$(proxy_endpoint http://user:pw@proxy.example.com:3128/)" 'proxy.example.com 3128'
eq "$(proxy_endpoint https://proxy.example.com)" 'proxy.example.com 443'
eq "$(proxy_endpoint 'http://[::1]:8080')" '::1 8080'
no proxy_endpoint socks5://127.0.0.1:1080
ok is_loopback 127.0.0.1
ok is_loopback localhost
no is_loopback 10.0.0.1

it "allow entries are address:port with a literal address"
ok valid_allow 10.0.0.5:3142
ok valid_allow '[fd00::5]:3142'
no valid_allow cache.example.com:3142
no valid_allow 10.0.0.5

it "the egress rules let jobs reach DNS, allowed endpoints and the internet, and reject the rest"
rules=$(nft_rules $'192.0.2.10\n2001:db8::10\n' '10.0.0.5:3142 [fd00::5]:3142')
eq "$(grep -c 'ip daddr 169.254.1.1 meta l4proto { tcp, udp } th dport 53 accept' <<<"$rules")" 1
eq "$(grep -c 'ip daddr 10.0.0.5 tcp dport 3142 accept' <<<"$rules")" 1
eq "$(grep -c 'ip6 daddr fd00::5 tcp dport 3142 accept' <<<"$rules")" 1
eq "$(grep -c '192.168.0.0/16' <<<"$rules")" 1
eq "$(grep -c '169.254.0.0/16' <<<"$rules")" 1
eq "$(grep -c ', 192.0.2.10 }' <<<"$rules")" 1
eq "$(grep -c ', 2001:db8::10 }' <<<"$rules")" 1
# allowed endpoints and DNS come before the rejections
eq "$(grep -n 'accept\|reject' <<<"$rules" | awk -F: '/reject/ { r = r ? r : $1 } /dport/ { a = $1 } END { print (a + 0 < r + 0) }')" 1
eq "$(grep -c 'policy drop' <<<"$rules")" 1

it "the mirror comes from the machine's apt sources, deb822 or one-line"
tmp=$(mktemp -d)
cat >"$tmp/ubuntu.sources" <<'EOF'
# a comment
Types: deb
URIs: http://mirrors.example.com/ubuntu/
Suites: noble noble-updates noble-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: http://security.example.com/ubuntu/
Suites: noble-security
Components: main restricted universe multiverse
EOF
eq "$(mirrors_from_sources "$tmp/ubuntu.sources" noble)" 'http://mirrors.example.com/ubuntu/ http://security.example.com/ubuntu/'
cat >"$tmp/sources.list" <<'EOF'
deb [arch=amd64] http://mirror.example.org/ubuntu noble main universe
deb http://mirror.example.org/ubuntu noble-security main
EOF
eq "$(mirrors_from_sources "$tmp/sources.list" noble)" 'http://mirror.example.org/ubuntu http://mirror.example.org/ubuntu'
eq "$(mirrors_from_sources "$tmp/sources.list" jammy)" ''

it "apt's mirror list method resolves to the list's first URL; other URIs debootstrap cannot use give nothing"
printf '# a comment\nhttp://mirror.example.com/ubuntu/\tpriority:1\nhttps://archive.example.com/ubuntu/\tpriority:2\n' >"$tmp/apt-mirrors.txt"
eq "$(mirror_url "mirror+file:$tmp/apt-mirrors.txt")" http://mirror.example.com/ubuntu/
eq "$(mirror_url http://mirror.example.org/ubuntu)" http://mirror.example.org/ubuntu
eq "$(mirror_url "mirror+file:$tmp/missing.txt")" ''
eq "$(mirror_url cdrom:/media/ubuntu)" ''
eq "$(mirror_url mirror://mirrors.example.com/mirrors.txt)" ''

it "configuration files are read without being evaluated"
printf 'CPUS=4\nPROXY=$(touch %s/pwned)\nnot a line\n' "$tmp" >"$tmp/node.conf"
conf_read "$tmp/node.conf"
eq "${CFG[CPUS]}" 4
eq "${CFG[PROXY]}" "\$(touch $tmp/pwned)"
no test -e "$tmp/pwned"
CFG=([CPUS]=2 [MEMORY_GB]=8)
conf_write "$tmp/out.conf" CPUS MEMORY_GB PROXY
eq "$(cat "$tmp/out.conf")" $'CPUS=2\nMEMORY_GB=8\nPROXY='

it "options with '-' are stored under '_', and --key=value works"
OPT=() POSITIONAL=()
parse_options --cpu-list=2-3 --token-stdin --cores 4 -y unregister-me
eq "${OPT[cpu_list]}" 2-3
eq "${OPT[token_stdin]}" 1
eq "${OPT[cores]}" 4
eq "${OPT[yes]}" 1
eq "${POSITIONAL[0]}" unregister-me

it "a token read from standard input lands in the caller's variable, even one named token"
caller() {
  local token
  OPT=([token_stdin]=1)
  read_token token registration <<<'  AABBCCDDEEFFGGHHIIJJKKLLMM123 '
  printf '%s' "${token-unset}"
}
eq "$(caller)" AABBCCDDEEFFGGHHIIJJKKLLMM123
caller_other() {
  local secret
  OPT=([token_stdin]=1)
  read_token secret removal <<<'AABBCCDDEEFFGGHHIIJJKKLLMM456'
  printf '%s' "${secret-unset}"
}
eq "$(caller_other)" AABBCCDDEEFFGGHHIIJJKKLLMM456

it "an answer lands in the caller's variable, even one named answer"
caller_ask() {
  local answer
  open_tty() { TTY=0; }
  ask answer "Remove everything? Type yes" yes
  printf '%s' "${answer-unset}"
}
eq "$(caller_ask)" yes

it "a token on the command line is refused"
eq "$( (parse_options --token ABC) 2>&1)" "$(printf '%serror:%s the token is never taken from the command line (it would stay in your shell history); you will be asked for it, or use --token-stdin' "$RED" "$RESET")"

it "the registration script passes the token in the environment only, never as an argument"
declare -A NODE=([PROXY]='' [MIRROR]=x)
ARCH=x64
script=$(register_script example-repo https://github.com/example/repo box-node heavy '' AABBCCDDEEFFGGHHIIJJKKLLMM123 2)
eq "$(grep -c "^export ACTIONS_RUNNER_INPUT_TOKEN='AABBCCDDEEFFGGHHIIJJKKLLMM123'$" <<<"$script")" 1
eq "$(grep -c 'AABBCCDDEEFFGGHHIIJJKKLLMM123' <<<"$script")" 1
eq "$(grep -c '^unset ACTIONS_RUNNER_INPUT_TOKEN$' <<<"$script")" 1

it "every registration gets the node-runner label, before the owner's own labels"
eq "$(grep -c -- "--labels 'node-runner,heavy'" <<<"$script")" 1
eq "$(grep -c -- "--labels 'node-runner'$" <<<"$(register_script example-repo https://github.com/example/repo box-node '' '' AABBCCDDEEFFGGHHIIJJKKLLMM123 1)")" 1

it "a registration gets its user anew, owns its directory alone, and configures the runner as that user"
# the runner's archive names its files' owner "runner": unpacked as root's, and a directory an earlier attempt left is
# root's again, so that neither counts as a runner's user's before the new user is made
eq "$(grep -c '^  tar --no-same-owner -xzf runner.tgz$' <<<"$script")" 1
eq "$(grep -n -e '^chown -R 0:0 /opt/actions-runner/example-repo$' -e '^fresh_user 2$' <<<"$script" | cut -d: -f2- | tr '\n' ' ')" \
  "chown -R 0:0 /opt/actions-runner/example-repo fresh_user 2 "
eq "$(grep -c '^fresh_user 2$' <<<"$script")" 1
eq "$(grep -c '^chown -R 1002:1002 /opt/actions-runner/example-repo$' <<<"$script")" 1
eq "$(grep -c '^chmod 700 /opt/actions-runner/example-repo$' <<<"$script")" 1
eq "$(grep -c '^runuser -u runner2 -- ./config.sh ' <<<"$script")" 1
ok bash -n <<<"$script"

it "the setup script is valid bash, and so are the scripts it writes"
NODE=([MIRROR]=http://mirrors.example.com/ubuntu/ [SECURITY_MIRROR]=http://security.example.com/ubuntu/ [PACKAGES]=ci [EXTRA_PACKAGES]='')
ok bash -n <(setup_script)
ok bash -n <(start_script)
ok sh -n <(job_started_hook)
ok sh -n <(job_completed_hook)

it "the container's package progress comes out as apt reports it, not all at once when apt has finished"
# apt_progress as the setup script defines it, with a stand-in apt-get that reports 50% and 90% downloaded (apt's last
# report can come before 100%), then 100% installed, a second apart, with lines between them that add no fifth or carry
# no percentage. awk is mawk, as in the container (Ubuntu's minimal system has no other).
progress=$(sed -n '/^apt_progress() {$/,/^}$/p' <(setup_script))
shim=$(mktemp -d)
if command -v mawk >/dev/null; then ln -s "$(command -v mawk)" "$shim/awk"; fi
timed=$(
  PATH=$shim:$PATH
  apt-get() {
    if [[ " $* " == *' --print-uris '* ]]; then
      printf "'http://mirrors.example.com/ubuntu/pool/a.deb' a.deb 2097152 SHA256:00\n"
      return
    fi
    echo 'dlstatus:1:50.0000:Retrieving file 1 of 2' >&3
    echo 'dlstatus:1:55.0000:Retrieving file 1 of 2 (1s remaining)' >&3
    sleep 1
    echo 'dlstatus:2:90.0000:Retrieving file 2 of 2' >&3
    echo 'pmstatus:a:10:Preparing a' >&3
    echo 'pmstatus:a:unknown:a stand-in line without a percentage' >&3
    sleep 1
    echo 'pmstatus:a:100:Installed a' >&3
  }
  set -euo pipefail
  eval "$progress"
  apt_progress packages install a | while IFS= read -r line; do printf '%s %s\n' "${EPOCHREALTIME//[!0-9]/}" "$line"; done
)
rm -rf "$shim"
eq "$(cut -d' ' -f2- <<<"$timed")" $'    packages: 1 packages to download, 2 MB\n    packages: 40% downloaded\n    packages: 80% downloaded\n    packages: 100% installed'
at() { grep -F "$1" <<<"$timed" | cut -d' ' -f1; }
ok test $(($(at '100% installed') - $(at '40% downloaded'))) -ge 1500000

it "a newer version has a higher major, minor or patch number, compared as numbers"
ok version_newer 0.2.0 0.1.0
ok version_newer 0.10.0 0.9.1
ok version_newer 1.0.0 0.99.99
ok version_newer 0.1.10 0.1.9
no version_newer 0.1.0 0.1.0
no version_newer 0.1.0 0.2.0
no version_newer 0.9.1 0.10.0
no version_newer '' 0.1.0
no version_newer 0.2.0 ''
no version_newer 0.2 0.1.0
no version_newer 0.3.0-rc1 0.2.0
no version_newer '0.3.0;reboot' 0.2.0

it "a script's version and container upkeep are read from the file without running it"
printf '#!/usr/bin/env bash\ntouch %s/ran\nreadonly VERSION=1.20.3\nreadonly UPKEEP=7\n' "$tmp" >"$tmp/nr"
eq "$(script_version "$tmp/nr")" 1.20.3
eq "$(script_upkeep "$tmp/nr")" 7
no test -e "$tmp/ran"
printf 'readonly VERSION=$(reboot)\nreadonly UPKEEP=1; reboot\n' >"$tmp/odd"
eq "$(script_version "$tmp/odd")" ''
eq "$(script_upkeep "$tmp/odd")" ''
eq "$(script_version "$tmp/missing")" ''
eq "$(script_version "$here/../node-runner")" "$VERSION"
eq "$(script_upkeep "$here/../node-runner")" "$UPKEEP"

it "the update options: --auto is a flag, --auto-update takes on or off and nothing else"
eq "$(
  parse_options update --auto
  printf '%s' "${OPT[auto]-}"
)" 1
eq "$(
  parse_options set --auto-update=off
  printf '%s' "${OPT[auto_update]-}"
)" off
auto_update_from() {
  OPT=([auto_update]=$1)
  NODE=([AUTO_UPDATE]=unchanged)
  choose_network
  printf '%s' "${NODE[AUTO_UPDATE]}"
}
eq "$(auto_update_from on)" on
eq "$(auto_update_from off)" off
(auto_update_from maybe) >/dev/null 2>&1
eq "$?" 1
eq "$(
  OPT=()
  NODE=([AUTO_UPDATE]=on)
  choose_network
  printf '%s' "${NODE[AUTO_UPDATE]}"
)" on

it "debootstrap's downloads try IPv4 first, and a stalled one times out instead of hanging"
rc=$(wgetrc_text)
eq "$(grep -c '^prefer_family = IPv4$' <<<"$rc")" 1
eq "$(grep -c '^connect_timeout = [1-9][0-9]*$' <<<"$rc")" 1
eq "$(grep -c '^read_timeout = [1-9][0-9]*$' <<<"$rc")" 1

it "the daily update runs node-runner update --auto at a random time, and catches up after the machine was off"
service=$(update_service_text)
eq "$(grep -c "^ExecStart=$BIN update --auto$" <<<"$service")" 1
eq "$(grep -c '^Type=oneshot$' <<<"$service")" 1
eq "$(grep -c "^ConditionPathExists=$CONF$" <<<"$service")" 1
timer=$(update_timer_text)
eq "$(grep -c '^OnCalendar=daily$' <<<"$timer")" 1
eq "$(grep -c '^RandomizedDelaySec=' <<<"$timer")" 1
eq "$(grep -c '^Persistent=true$' <<<"$timer")" 1

it "a planned change is described by what it changes"
printf 'CPUS=8\nCPU_LIST=0-7\nMEMORY_GB=14\nPROXY=\nALLOW=\n' >"$tmp/now.conf"
printf 'CPUS=8\nCPU_LIST=0-7\nMEMORY_GB=12\nPROXY=\nALLOW=\nSINCE=2026-12-22 09:40 UTC\n' >"$tmp/planned.conf"
eq "$(planned_text "$tmp/now.conf" "$tmp/planned.conf")" 'memory 14 GB to 12 GB'
printf 'CPUS=4\nCPU_LIST=4-7\nMEMORY_GB=14\nPROXY=http://192.0.2.1:3128\nALLOW=\n' >"$tmp/planned.conf"
eq "$(planned_text "$tmp/now.conf" "$tmp/planned.conf")" 'CPUs 0-7 (8) to 4-7 (4), proxy none to http://192.0.2.1:3128'

it "the limits a change touches are named; an unchanged node names none"
declare -A NODE=([CPUS]=8 [CORES]='' [CPU_LIST]=0-7 [MEMORY_GB]=14 [PROXY]='' [ALLOW]='')
declare -A saved=([CPUS]=8 [CORES]='' [CPU_LIST]=0-7 [MEMORY_GB]=14 [PROXY]='' [ALLOW]='')
eq "$(changed_limits saved)" ''
NODE[MEMORY_GB]=12 NODE[ALLOW]=192.0.2.5:3142
eq "$(changed_limits saved)" 'MEMORY_GB ALLOW'

it "the planned change's service runs before the container, also at boot, while a change waits"
service=$(planned_service_text)
eq "$(grep -c "^ExecStart=$BIN _apply-planned$" <<<"$service")" 1
eq "$(grep -c "^ConditionPathExists=$PLANNED$" <<<"$service")" 1
eq "$(grep -c "^Before=$UNIT$" <<<"$service")" 1
eq "$(grep -c '^TimeoutStartSec=infinity$' <<<"$service")" 1
eq "$(grep -c '^WantedBy=multi-user.target$' <<<"$service")" 1

it "a disk size is a whole number of GB, with or without G or GB"
eq "$(parse_gb 150)" 150
eq "$(parse_gb 150G)" 150
eq "$(parse_gb 150gb)" 150
no parse_gb 0
no parse_gb 1.5
no parse_gb -3
no parse_gb ''
no parse_gb none

it "a new install's disk is 150 GB, or less where the machine's disk cannot give that and keep 10 GB free"
eq "$(default_disk_gb 900)" 150
eq "$(default_disk_gb 160)" 150
eq "$(default_disk_gb 140)" 130
eq "$(default_disk_gb 15)" 5

it "a planned change of the disk says so"
printf 'CPUS=8\nCPU_LIST=0-7\nMEMORY_GB=14\nDISK_GB=150\nPROXY=\nALLOW=\n' >"$tmp/now.conf"
printf 'CPUS=8\nCPU_LIST=0-7\nMEMORY_GB=14\nDISK_GB=100\nPROXY=\nALLOW=\n' >"$tmp/planned.conf"
eq "$(planned_text "$tmp/now.conf" "$tmp/planned.conf")" 'disk 150 GB to 100 GB'
printf 'CPUS=8\nCPU_LIST=0-7\nMEMORY_GB=14\nPROXY=\nALLOW=\n' >"$tmp/now.conf"
eq "$(planned_text "$tmp/now.conf" "$tmp/planned.conf")" 'disk no cap to 100 GB'
printf 'CPUS=8\nCPU_LIST=0-7\nMEMORY_GB=14\nDISK_GB=none\nPROXY=\nALLOW=\n' >"$tmp/planned.conf"
eq "$(planned_text "$tmp/now.conf" "$tmp/planned.conf")" ''

it "a first cap and a smaller one stop the container; a larger one does not, nor does keeping none"
NODE=([DISK_GB]=100)
ok disk_needs_stop ''
ok disk_needs_stop none
ok disk_needs_stop 150
no disk_needs_stop 80
NODE=([DISK_GB]=none)
no disk_needs_stop ''
NODE[DISK_GB]=''
no disk_needs_stop ''

it "the disk changes the limits a change touches"
NODE=([CPUS]=8 [CORES]='' [CPU_LIST]=0-7 [MEMORY_GB]=14 [DISK_GB]=150 [PROXY]='' [ALLOW]='')
saved=([CPUS]=8 [CORES]='' [CPU_LIST]=0-7 [MEMORY_GB]=14 [DISK_GB]=100 [PROXY]='' [ALLOW]='')
eq "$(changed_limits saved)" 'DISK_GB'

it "the capped disk is the image, mounted where the container's files are, giving freed blocks back"
mount=$(mount_unit_text)
eq "$(grep -c "^What=$IMAGE$" <<<"$mount")" 1
eq "$(grep -c "^Where=$ROOTFS$" <<<"$mount")" 1
eq "$(grep -c '^Type=ext4$' <<<"$mount")" 1
eq "$(grep -c '^Options=loop,discard,noatime$' <<<"$mount")" 1
if command -v systemd-escape >/dev/null; then eq "$(systemd-escape --path --suffix=mount "$ROOTFS")" "$MOUNT_UNIT"; fi
# (the service's unit, as write_unit writes it: it waits for the image to be mounted)
eq "$(sed -n '/^write_unit() {/,/^}/p' "$here/../node-runner" | grep -c '^RequiresMountsFor=\$ROOTFS$')" 1

# ---------------------------------------------------------------------------------------------------------------
# A user per runner and one job at a time (ADR-0008)

it "each runner has a user of its own: runner for the first, runnerN for the others"
eq "$(runner_user 1)" runner
eq "$(runner_user 2)" runner2
eq "$(runner_user 42)" runner42

it "a new registration takes the lowest number whose uid (1000 + N) no runner's directory has"
eq "$(free_runner_number)" 1
eq "$(free_runner_number 1001)" 2
eq "$(free_runner_number 1001 1003)" 2
eq "$(free_runner_number 1002 1003)" 1
eq "$(free_runner_number 10012)" 1
no free_runner_number $(seq 1001 1099)

it "the start script is root in the container only with the setup that starts each runner as its own user"
old=$(payload_args 4) new=$(payload_args $USERS_UPKEEP)
eq "$old" "--user=runner --chdir=/home/runner --drop-capability=all"
eq "$(grep -c -- '--user' <<<"$new")" 0
# what systemd-nspawn 255 grants a payload (its default set, and CAP_NET_ADMIN with --private-network) is dropped,
# but for the four the start script needs
granted=(AUDIT_CONTROL AUDIT_WRITE CHOWN DAC_OVERRIDE DAC_READ_SEARCH FOWNER FSETID IPC_OWNER KILL LEASE
  LINUX_IMMUTABLE MKNOD NET_ADMIN NET_BIND_SERVICE NET_BROADCAST NET_RAW SETFCAP SETGID SETPCAP SETUID SYS_ADMIN SYS_BOOT
  SYS_CHROOT SYS_NICE SYS_PTRACE SYS_RESOURCE SYS_TTY_CONFIG)
kept=''
for c in "${granted[@]}"; do [[ ,${new#--drop-capability=}, == *",CAP_$c,"* ]] || kept+=" $c"; done
eq "$kept" " KILL SETGID SETPCAP SETUID"
# and those four are what check finds the start script has: KILL 5, SETGID 6, SETUID 7, SETPCAP 8
eq "$(printf '%016x' $(((1 << 5) | (1 << 6) | (1 << 7) | (1 << 8))))" "$PAYLOAD_CAPS"
eq "$(sed -n '/^write_unit() {/,/^}/p' "$here/../node-runner" | grep -c 'payload=$(payload_args "${NODE\[UPKEEP\]:-0}")')" 1

it "the isolation probe is shell that tests the runner's user, and every other runner's directory and home"
probe=$(apart_probe example-two runner2 1002 example-one runner example-3 runner3)
ok bash -n <<<"$probe"
eq "$(grep -c '^apart /opt/actions-runner/example-one runner\\ directory\\ of\\ example-one$' <<<"$probe")" 1
eq "$(grep -c '^apart /home/runner3 home\\ of\\ runner3$' <<<"$probe")" 1
eq "$(grep -c '= 1002 ]' <<<"$probe")" 1

it "the isolation probe fails a user that sees others' processes, or another runner's directory that is not there"
# (here, outside the container, this user sees root's processes, and there is no runner directory)
out=$(apart_probe example-two me "$(id -u)" example-x nobody-x | bash 2>&1)
eq "$?" 1
eq "$(grep -c "^  ok    example-two runs as me (uid $(id -u))" <<<"$out")" 1
eq "$(grep -c '^  FAIL  me sees processes of uids 0 ' <<<"$out")" 1
eq "$(grep -c '^  FAIL  there is no runner directory of example-x to test' <<<"$out")" 1

it "the check finds a /proc that shows every user's processes, or that lost a flag nspawn mounted it with"
# the container's /proc as nspawn mounts it, then after the remount (mountinfo: the options, optional fields, a dash,
# the type, the source, the filesystem's options)
nspawn='1490 1478 0:73 / /proc rw,nosuid,nodev,noexec,relatime shared:752 master:3 - proc proc rw'
hidden='1490 1478 0:73 / /proc rw,nosuid,nodev,noexec,relatime shared:752 master:3 - proc proc rw,hidepid=invisible'
sys='1491 1490 0:73 /sys /proc/sys ro,nosuid,nodev,noexec,relatime - proc proc rw'
eq "$(proc_faults <<<"$hidden")" ""
eq "$(proc_faults <<<"$hidden"$'\n'"$sys")" ""
eq "$(proc_faults <<<"$nspawn")" "the container's /proc shows every user's processes (no hidepid)"
eq "$(proc_faults <<<"${hidden/nodev,/}")" "the container's /proc is not nodev"
eq "$(proc_faults <<<"${hidden/nosuid,nodev,noexec,/}")" "the container's /proc is not nosuid
the container's /proc is not nodev
the container's /proc is not noexec"
# where mounts are stacked on /proc, the one on top counts: the last in the table
eq "$(proc_faults <<<"${nspawn/1490/1480}"$'\n'"$hidden")" ""
eq "$(proc_faults <<<"$hidden"$'\n'"${nspawn/1490/1500}")" "the container's /proc shows every user's processes (no hidepid)"
eq "$(proc_faults <<<"$sys")" "the container has no /proc"
eq "$(proc_faults <<<"${hidden/- proc proc/- tmpfs tmpfs}")" "the container has no /proc"

it "this machine's own mount hides the container's processes and keeps /proc's flags: no program of the container runs as root here"
attach=$(sed -n '/^cmd_attach() {/,/^}/p' "$here/../node-runner")
eq "$(grep -cF 'mount -N "/proc/$leader/ns/mnt" --options-source=disable -i -n -o "remount,$PROC_FLAGS,hidepid=invisible" /proc' <<<"$attach")" 1
eq "$PROC_FLAGS" nosuid,nodev,noexec
# nsenter into the container's mount namespace but not its user namespace runs the container's programs as this
# machine's root (and a set-uid one as the container's root, without root's rights here)
eq "$(grep -v '^[[:space:]]*#' "$here/../node-runner" | grep 'nsenter' | grep -- '--mount' | grep -vc -- '--all\|--user')" 0

it "a job that waits for the node's other job says so in its log, and how long it waited"
hook=$(job_started_hook)
ok sh -n <<<"$hook"
eq "$(grep -c 'node-runner: this node runs one job at a time' <<<"$hook")" 1
eq "$(grep -c 'this job waited' <<<"$hook")" 1
# the lock is the start script's, and the hook holds it until the job's worker, its parent, has exited
eq "$(grep -c '9</run/node-runner/job.lock' <<<"$hook")" 1
eq "$(grep -c ': >"$run/job.lock"' <<<"$(start_script)")" 1

# ---------------------------------------------------------------------------------------------------------------
# Reports to a monitor (ADR-0007)

it "the monitor's address is https with a plain path; a service token's id is a plain word"
ok valid_report_url https://monitor.example.com/api/nodes/report
ok valid_report_url https://127.0.0.1:18443/api/nodes/report
ok valid_report_url https://monitor.example.com
no valid_report_url http://monitor.example.com/api/nodes/report
no valid_report_url 'https://monitor.example.com/api/nodes/report?key=x'
no valid_report_url 'https://user@monitor.example.com/report'
no valid_report_url $'https://monitor.example.com/report\nX-Evil: 1'
ok valid_report_id 0123456789abcdef.access
no valid_report_id ''
no valid_report_id 'two words'
no valid_report_id 'id:with-colon'

it "a report key is 16 to 1024 printable ASCII characters without spaces, so it cannot end its header line"
ok valid_report_key 0123456789abcdef
ok valid_report_key "cfast_$(printf 'x%.0s' {1..48})"
ok valid_report_key "$(printf 'k%.0s' {1..1024})"
no valid_report_key 0123456789abcde
no valid_report_key "$(printf 'k%.0s' {1..1025})"
no valid_report_key '0123456789 abcdef'
no valid_report_key $'0123456789abcdef\nX-Evil: 1'
no valid_report_key $'0123456789abcdef\r'
no valid_report_key 'ключключключключ'

it "the key goes in header lines for curl's standard input: both Access headers with an id, else a bearer token"
eq "$(report_headers 0123.access s3cret-s3cret-s3cret)" $'CF-Access-Client-Id: 0123.access\nCF-Access-Client-Secret: s3cret-s3cret-s3cret'
eq "$(report_headers '' s3cret-s3cret-s3cret)" 'Authorization: Bearer s3cret-s3cret-s3cret'

it "the report key is read from standard input, trimmed, into the caller's variable, and a bad one is refused unshown"
caller_key() {
  local key
  OPT=([report_key_stdin]=1)
  read_report_key key <<<'  cfast_0123456789abcdefABCDEF  '
  printf '%s' "${key-unset}"
}
eq "$(caller_key)" cfast_0123456789abcdefABCDEF
refused=$( (
  OPT=([report_key_stdin]=1)
  read_report_key key <<<'short secret'
) 2>&1)
eq "$refused" "$(printf '%serror:%s that does not look like a report key (16 to 1024 printable characters, no spaces)' "$RED" "$RESET")"
no grep -q 'short secret' <<<"$refused"

it "the report key on the command line is refused, also as --report-key=KEY, and the refusal does not show it"
refused=$( (parse_options --report-key cfast_0123456789abcdef) 2>&1)
eq "$refused" "$(printf '%serror:%s the report key is never taken from the command line (it would stay in your shell history); you will be asked for it, or use --report-key-stdin' "$RED" "$RESET")"
refused=$( (parse_options --report-key=cfast_0123456789abcdef) 2>&1)
no grep -q cfast_0123456789abcdef <<<"$refused"
ok grep -q 'never taken from the command line' <<<"$refused"

it "--report and --report-id take values, --report-key-stdin is a flag"
OPT=() POSITIONAL=()
parse_options --report https://monitor.example.com/api/nodes/report --report-id=0123.access --report-key-stdin
eq "${OPT[report]}" https://monitor.example.com/api/nodes/report
eq "${OPT[report_id]}" 0123.access
eq "${OPT[report_key_stdin]}" 1

it "the monitor's answer reads as accepted, refused or failed, with the reason it named, or as no answer"
eq "$(answer_text 200)" 'accepted (HTTP 200)'
eq "$(answer_text 204 not_linked)" 'accepted (HTTP 204)'
eq "$(answer_text 403 not_linked)" 'refused (HTTP 403: not_linked)'
eq "$(answer_text 401)" 'refused (HTTP 401)'
eq "$(answer_text 302)" 'refused (HTTP 302)'
eq "$(answer_text 502)" 'failed (HTTP 502)'
eq "$(answer_text 000)" 'no answer'
eq "$(answer_text '')" 'no answer'

it "a refusal's reason is the error code of its JSON body's first 4 KiB, and only a plain code passes"
eq "$(answer_error '{"error":"not_linked"}')" not_linked
eq "$(answer_error '{"ok": false, "error" : "wrong_name", "detail": "no"}')" wrong_name
eq "$(answer_error '{"error":"invalid_token","error_description":"Missing or invalid access token"}')" invalid_token
eq "$(answer_error '<html><body>Forbidden</body></html>')" ''
eq "$(answer_error '{"error":"two words"}')" ''
eq "$(answer_error $'{"error":"\e[31mred"}')" ''
eq "$(answer_error '{"error":""}')" ''
eq "$(answer_error "{\"error\":\"$(printf 'a%.0s' {1..65})\"}")" ''
eq "$(answer_error "{\"pad\":\"$(printf '%4100s' '')\",\"error\":\"late\"}")" ''

it "of several runner names' answers, the first refusal stands for them all, else the first answer"
ok answer_stands '' 200
ok answer_stands '' 403
ok answer_stands 200 403
ok answer_stands 204 000
no answer_stands 200 200
no answer_stands 403 200
no answer_stands 403 401

it "what to do about an answer: link the key to the runner name it was for, check the address or the key; nothing once accepted"
eq "$(answer_hint 200 '' box-node)" ''
eq "$(answer_hint 200 not_linked box-node)" ''
eq "$(answer_hint 403 not_linked box-node)" "on the monitor, link this key's Client ID to box-node"
eq "$(answer_hint 403 wrong_name box-node)" "on the monitor, link this key's Client ID to box-node as well"
eq "$(answer_hint 409 wrong_name box-node)" "on the monitor, link this key's Client ID to box-node as well"
eq "$(answer_hint 403 report_only box-node)" 'the key may only send reports, and this address takes none: check the address'
ok grep -q 'sign-in page.*set --report' <<<"$(answer_hint 302 '' box-node)"
ok grep -q 'expired or been revoked.*set --report' <<<"$(answer_hint 401 '' box-node)"
ok grep -q 'expired or been revoked' <<<"$(answer_hint 401 invalid_token box-node)"
eq "$(answer_hint 403 '' box-node)" 'check the address and the key'
eq "$(answer_hint 404 '' box-node)" 'check the address'
eq "$(answer_hint 503 '' box-node)" 'the monitor has a problem of its own'
eq "$(answer_hint 000 '' box-node)" 'check the address, and that this machine can reach it'

it "a report is JSON in the monitor's format; strings are escaped, cut at 200 bytes, without control characters"
eq "$(report_json box-node online false 0.5.0 2 4 9 '')" \
  '{"name":"box-node","phase":"online","working":false,"agent":"node-runner","client":"0.5.0","memoryGb":4,"cpus":2,"diskGb":9,"faults":[]}'
eq "$(report_json box-node paused true 0.5.0 2 4 none '')" \
  '{"name":"box-node","phase":"paused","working":true,"agent":"node-runner","client":"0.5.0","memoryGb":4,"cpus":2,"diskGb":null,"faults":[]}'
eq "$(json_str 'say "hi" \ bye')" '"say \"hi\" \\ bye"'
eq "$(json_str $'tab\there\x01\x1f')" '"tabhere"'
eq "$(json_str "$(printf 'n%.0s' {1..300})")" "\"$(printf 'n%.0s' {1..200})\""
eq "$(fault_json disk down full 2026-12-22T12:00:00.000Z 1 96 resources '')" \
  '{"kind":"disk","level":"down","cause":"full","since":"2026-12-22T12:00:00.000Z","count":1,"value":96,"detail":null,"job":null,"fix":"resources"}'
eq "$(fault_json cutoff attention now 2026-12-22T12:00:00.000Z 2 '' '' "$(job_json OWNER/REPO 'build (ubuntu)')")" \
  '{"kind":"cutoff","level":"attention","cause":"now","since":"2026-12-22T12:00:00.000Z","count":2,"value":null,"detail":null,"job":{"repo":"OWNER/REPO","workflow":"","name":"build (ubuntu)","url":null},"fix":null}'
if command -v jq >/dev/null; then
  report=$(report_json 'odd "name"' online false 0.5.0 2 4 9 "$(fault_json clock attention computer 2026-12-22T12:00:00.000Z 1 -75 time '')")
  json_ok() { jq -e "$1" >/dev/null 2>&1 <<<"$2"; }
  ok json_ok '.name == "odd \"name\"" and (.faults | length == 1) and .faults[0].value == -75' "$report"
fi

it "status names the node's state from systemd's view of its service"
eq "$(node_state active running 1 success 1)" 'running a job'
eq "$(node_state active running 1 success 0)" 'online, idle'
eq "$(node_state active running 0 success 0)" 'online, idle'
eq "$(node_state activating start 1 success 0)" starting
eq "$(node_state activating start-post 1 success 0)" starting
eq "$(node_state activating auto-restart 1 exit-code 0)" 'restarting after a failure (exit-code)'
eq "$(node_state activating auto-restart-queued 1 signal 0)" 'restarting after a failure (signal)'
eq "$(node_state deactivating stop-sigterm 1 success 0)" stopping
eq "$(node_state deactivating stop-sigterm 0 success 0)" stopping
eq "$(node_state inactive dead 1 success 0)" stopped
eq "$(node_state inactive dead 1 '' 0)" stopped
eq "$(node_state failed failed 1 timeout 0)" 'stopped (timeout)'
eq "$(node_state inactive dead 0 success 0)" paused
eq "$(node_state failed failed 0 exit-code 0)" paused

it "the phase comes from the command at work, a change that waits for the job, and the service's state"
eq "$(report_phase install 0 0 0)" setting_up
eq "$(report_phase register 0 1 1)" setting_up
eq "$(report_phase upgrade 0 0 1)" upgrading
eq "$(report_phase update 0 1 1)" updating
eq "$(report_phase unregister 0 1 1)" removing
eq "$(report_phase uninstall 0 1 1)" removing
eq "$(report_phase '' 1 1 1)" draining
eq "$(report_phase _apply-planned 1 0 1)" draining
eq "$(report_phase pause 0 1 1)" draining
eq "$(report_phase pause 0 0 0)" paused
eq "$(report_phase set 0 1 1)" online
eq "$(report_phase '' 0 1 1)" online
eq "$(report_phase '' 0 0 1)" offline
eq "$(report_phase '' 0 0 0)" paused

it "a repository's URL names it, an organization's does not; a Runner.Worker's path names its registration"
eq "$(repo_of https://github.com/OWNER/REPO)" OWNER/REPO
eq "$(repo_of https://github.com/an-org)" ''
eq "$(worker_instance /opt/actions-runner/example-one/bin/Runner.Worker)" example-one
eq "$(worker_instance /opt/actions-runner/example-one/bin.2.340.0/Runner.Worker)" example-one
eq "$(worker_instance bin/Runner.Worker)" ''
eq "$(worker_instance /opt/actions-runner/example-one/bin/Runner.Listener)" ''
eq "$(worker_instance /tmp/opt/actions-runner/x/bin/Runner.Worker)" ''

it "the runners' words, jobs and stops in the container's journal become events"
eq "$(
  awk "$RUNNER_EVENTS_AWK" <<'EOF'
1766404800.123456 box node-runner[5]: √ Connected to GitHub
1766404801.5 box node-runner[5]: 2026-12-22 12:00:01Z: Listening for Jobs
1766404802 box node-runner[5]: 2026-12-22 12:00:02Z: Running job: build (ubuntu, 24)
1766404803 box node-runner[5]: 2026-12-22 12:00:03Z: Job build (ubuntu, 24) completed with result: Succeeded
1766404804 box node-runner[5]: 2026-12-22 12:00:04Z: Runner connect error: The HTTP request timed out. Retrying until reconnected.
1766404805 box node-runner[5]: 2026-12-22 12:00:05Z: Runner reconnected.
1766404806 box systemd[1]: Started node-runner.service - node-runner: GitHub Actions runner container.
1766404807 box node-runner[5]: Runner registration has been deleted from the server, please re-configure.
1766404808 box node-runner[5]: Runner is not configured.
1766404809 box node-runner[5]: node-runner: the runner in /opt/actions-runner/one/ is no longer registered
1766404810 box node-runner[5]: The runner's clock may be out of sync with the server time.
1766404811 box node-runner[5]: node-runner: the runner in /opt/actions-runner/one/ took another job as it stopped; that job is stopped too, re-run it on GitHub
1766404812 box node-runner[5]: Current runner version: '2.339.1'
EOF
)" "1766404800 word ok
1766404801 word ok
1766404802 job build (ubuntu, 24)
1766404803 done
1766404804 word network
1766404805 word ok
1766404806 word starting
1766404807 word deleted
1766404808 word unconfigured
1766404809 word unconfigured
1766404810 word clock
1766404811 cut drain"

it "the kernel's memory kills count when the cap hit is the container's or one below it, and not otherwise"
eq "$(
  awk -v cg=/machine.slice/node-runner.service "$OOM_KILLS_AWK" <<'EOF'
1766404900.1 box kernel: oom-kill:constraint=CONSTRAINT_MEMCG,nodemask=(null),cpuset=/,mems_allowed=0,oom_memcg=/machine.slice/node-runner.service,task_memcg=/machine.slice/node-runner.service/payload,task=tail,pid=12,uid=1001
1766404901.1 box kernel: oom-kill:constraint=CONSTRAINT_MEMCG,nodemask=(null),cpuset=/,mems_allowed=0,oom_memcg=/machine.slice/node-runner.service/payload,task_memcg=/machine.slice/node-runner.service/payload,task=node,pid=13,uid=1001
1766404902.1 box kernel: oom-kill:constraint=CONSTRAINT_MEMCG,nodemask=(null),cpuset=/,mems_allowed=0,oom_memcg=/machine.slice/node-runner.service-other,task_memcg=/machine.slice/node-runner.service-other,task=x,pid=14,uid=0
1766404903.1 box kernel: oom-kill:constraint=CONSTRAINT_MEMCG,nodemask=(null),cpuset=/,mems_allowed=0,oom_memcg=/user.slice,task_memcg=/user.slice/user-1000.slice,task=y,pid=15,uid=1000
1766404904.1 box kernel: Memory cgroup out of memory: Killed process 12 (tail) total-vm:3145728kB
EOF
)" "1766404900 kill
1766404901 kill"

it "the report runs as a oneshot service with no start limit, only while the key is kept, every 30 s from a second after boot"
unit=$(report_service_text)
eq "$(grep -c "^ConditionPathExists=$REPORT_KEY$" <<<"$unit")" 1
eq "$(grep -c "^ExecStart=$BIN _report$" <<<"$unit")" 1
eq "$(grep -c '^Type=oneshot$' <<<"$unit")" 1
# (reports go after every change, which can come in a burst; systemd's default limit would refuse them, and fail the
# unit, after 5 starts in 10 s)
eq "$(sed -n '/^\[Unit\]$/,/^\[Service\]$/p' <<<"$unit" | grep -c '^StartLimitIntervalSec=0$')" 1
unit=$(report_timer_text)
eq "$(grep -c '^OnActiveSec=1s$' <<<"$unit")" 1
eq "$(grep -c '^OnUnitActiveSec=30s$' <<<"$unit")" 1
eq "$(grep -c '^WantedBy=timers.target$' <<<"$unit")" 1

# The judge, fed with facts and events as a run of _report gathers them (one registration, 4 GB, a capped disk)
declare -A NODE=([MEMORY_GB]=4 [UPKEEP]=$UPKEEP)
declare -A REPO_OF=(["example-one"]=OWNER/REPO)
fresh() {
  S=() HITS=() CUTS=() RESTARTS=()
  T=1766400000
}
facts() { F=([phase]=online [working]=0 [percent]=40 [capped]=1 [free_mb]=50000 [room_mb]=1000 [restarts]=0 [upkeep]=$UPKEEP [memory]=4 [oom]=0); }
# judge SECONDS [EVENTS]: a run that many seconds after T, with the facts as F holds them and the events given (their
# times in seconds after T, too)
judge() {
  NOW=$((T + $1))
  report_judge < <(printf '%s' "${2-}" | while read -r t rest; do printf '%s %s\n' "$((T + t))" "$rest"; done)
}
# The start of the spell of the fault of kind $1 (seconds on this machine's clock)
since_of() {
  local _r since kind
  for line in "${FAULT_LINES[@]}"; do
    IFS=$US read -r _r since kind _ <<<"$line"
    if [[ $kind == "$1" ]]; then printf '%s' "$since"; fi
  done
}
# The faults found, one per line: level kind cause count value fix job, down first, then the newest
found() {
  local _r since kind level cause count value fix name repo
  ((${#FAULT_LINES[@]})) || return 0
  printf '%s\n' "${FAULT_LINES[@]}" | LC_ALL=C sort -t "$US" -k1,1n -k2,2nr |
    while IFS=$US read -r _r since kind level cause count value fix name repo; do
      printf '%s %s %s %s %s %s %s\n' "$level" "$kind" "$cause" "$count" "${value:--}" "${fix:--}" "${name:+$repo:$name}"
    done
}

it "a node with nothing wrong reports no fault"
fresh
facts
judge 0
eq "$(found)" ''

it "a job memory ran out in is named, once however often it ran out, and counts from its first kill"
fresh
facts
judge 30 $'10 job build (ubuntu)\n20 kill\n21 kill\n'
eq "$(found)" 'attention memory oom 1 4 resources OWNER/REPO:build (ubuntu)'
eq "$(since_of memory)" $((T + 20))
judge 60 $'40 done\n45 job test\n50 kill\n'
eq "$(found)" 'attention memory oom 2 4 resources OWNER/REPO:test'

it "the memory fault clears after five more jobs, after a day, or once the memory is raised above what the job had"
fresh
facts
judge 30 $'10 job build\n20 kill\n'
judge 60 $'31 job a\n32 job b\n33 job c\n34 job d\n'
eq "$(found)" 'attention memory oom 1 4 resources OWNER/REPO:build'
judge 90 $'61 job e\n'
eq "$(found)" ''
fresh
facts
judge 30 $'10 job build\n20 kill\n'
F[memory]=5
judge 60
eq "$(found)" ''
fresh
facts
judge 30 $'10 job build\n20 kill\n'
judge 86419
eq "$(found)" 'attention memory oom 1 4 resources OWNER/REPO:build'
judge 86420
eq "$(found)" ''

it "kills the cgroup counted and the kernel's log did not show count as one, now, for the job that runs"
fresh
facts
judge 30 $'10 job build\n'
F[oom]=2
judge 60
eq "$(found)" 'attention memory oom 1 4 resources OWNER/REPO:build'
eq "$(since_of memory)" $((T + 60))

it "the disk counts between jobs: attention from 85%, down from 95%; a run during a job keeps the last verdict"
fresh
facts
F[percent]=90
judge 0
eq "$(found)" 'attention disk full 1 90 resources '
F[percent]=96
judge 30
eq "$(found)" 'down disk full 1 96 resources '
F[percent]=30 F[working]=1
judge 60
eq "$(found)" 'down disk full 1 96 resources '
F[working]=0
judge 90
eq "$(found)" ''
facts
F[percent]=90 F[capped]=0
judge 120
eq "$(found)" 'attention disk full 1 90 - '

it "a sparse image that could outgrow what this machine's disk has free, under 10 GB, needs attention"
fresh
facts
F[free_mb]=5000 F[room_mb]=20000
judge 0
eq "$(found)" 'attention disk drive 1 4.9 - '
F[room_mb]=4000
judge 30
eq "$(found)" ''
F[free_mb]=20000 F[room_mb]=90000
judge 60
eq "$(found)" ''

it "a deleted or unconfigured registration is down, and explains the service's state, which then has no fault"
fresh
facts
F[phase]=offline
judge 0 $'1 word deleted\n'
eq "$(found)" 'down registration deleted 1 - setup '
judge 300
eq "$(found)" 'down registration deleted 1 - setup '
judge 330 $'310 word starting\n'
eq "$(found)" ''

it "a container that should run is down once it has been stopped for two minutes"
fresh
facts
F[phase]=offline
judge 0
judge 90
eq "$(found)" ''
judge 120
eq "$(found)" 'down service stopped 1 - restart '
F[phase]=paused
judge 150
eq "$(found)" ''

it "a container systemd restarted three times within ten minutes is down; older restarts do not count"
fresh
facts
for i in 0 1 2; do
  F[restarts]=$i
  judge $((i * 60))
done
eq "$(found)" ''
F[restarts]=3
judge 180
eq "$(found)" 'down service crashing 3 - restart '
F[restarts]=3
judge 840
eq "$(found)" ''
fresh
facts
F[restarts]=5
judge 0
F[restarts]=0
judge 30
F[restarts]=2
judge 60
eq "$(found)" ''

it "a runner that cannot reach GitHub for a minute while the container runs is down, until it reconnects"
fresh
facts
judge 30 $'10 word network\n'
eq "$(found)" ''
judge 70
eq "$(found)" 'down network connect 1 - check '
eq "$(since_of network)" $((T + 10))
F[phase]=draining
judge 100
eq "$(found)" ''
F[phase]=online
judge 130 $'120 word ok\n'
eq "$(found)" ''

it "a clock a minute or more off the monitor's needs attention; GitHub refusing the runner for it is down"
fresh
facts
F[skew]=-75
judge 0
eq "$(found)" 'attention clock computer 1 -75 time '
F[skew]=59
judge 30
eq "$(found)" ''
F[skew]=400
judge 60 $'50 word clock\n'
eq "$(found)" 'down clock runner 1 400 time '

it "a container set up by an older node-runner needs attention, with the upkeep it lacks"
fresh
facts
F[upkeep]=$((UPKEEP - 1))
judge 0
eq "$(found)" "attention outdated upkeep 1 $UPKEEP restart "

it "a job cut off stays for a day, with the latest job and why it was cut off"
fresh
facts
judge 30 $'10 job build\n20 cut now\n21 done\n'
eq "$(found)" 'attention cutoff now 1 - - OWNER/REPO:build'
judge 60 $'40 job test\n50 cut drain\n'
eq "$(found)" 'attention cutoff drain 2 - - OWNER/REPO:test'
judge 86440
eq "$(found)" 'attention cutoff drain 1 - - OWNER/REPO:test'
judge 86460
eq "$(found)" ''

it "a gap of more than 5 minutes between runs starts the spells anew"
fresh
facts
F[phase]=offline
judge 0
judge 400
eq "$(found)" ''
judge 520
eq "$(found)" 'down service stopped 1 - restart '

it "the report's faults: down first, then the newest; times as the monitor's clock has them"
fresh
facts
F[percent]=90
judge 30 $'10 job build\n20 kill\n'
F[skew]=-120 F[phase]=offline
judge 60
judge 200
faults_json
if command -v jq >/dev/null; then
  eq "$(jq -r 'map(.kind) | join(" ")' <<<"[$FAULTS_JSON]")" 'service clock disk memory'
  eq "$(jq -r '.[0].since' <<<"[$FAULTS_JSON]")" "$(date -u -d "@$((T + 60 + 120))" +%Y-%m-%dT%H:%M:%S.000Z)"
fi

rm -rf "$tmp"
printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
