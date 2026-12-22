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
script=$(register_script example-repo https://github.com/example/repo box-node heavy '' AABBCCDDEEFFGGHHIIJJKKLLMM123)
eq "$(grep -c "^export ACTIONS_RUNNER_INPUT_TOKEN='AABBCCDDEEFFGGHHIIJJKKLLMM123'$" <<<"$script")" 1
eq "$(grep -c 'AABBCCDDEEFFGGHHIIJJKKLLMM123' <<<"$script")" 1
eq "$(grep -c '^unset ACTIONS_RUNNER_INPUT_TOKEN$' <<<"$script")" 1

it "every registration gets the node-runner label, before the owner's own labels"
eq "$(grep -c -- "--labels 'node-runner,heavy'" <<<"$script")" 1
eq "$(grep -c -- "--labels 'node-runner'$" <<<"$(register_script example-repo https://github.com/example/repo box-node '' '' AABBCCDDEEFFGGHHIIJJKKLLMM123)")" 1

it "the setup script is valid bash, and so are the scripts it writes"
NODE=([MIRROR]=http://mirrors.example.com/ubuntu/ [SECURITY_MIRROR]=http://security.example.com/ubuntu/ [PACKAGES]=ci [EXTRA_PACKAGES]='')
ok bash -n <(setup_script)
ok bash -n <(start_script)
ok sh -n <(job_started_hook)
ok sh -n <(job_completed_hook)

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

rm -rf "$tmp"
printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
