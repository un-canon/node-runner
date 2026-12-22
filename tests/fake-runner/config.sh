#!/bin/bash
# Test stand-in for the GitHub Actions runner's config.sh, used by tests/e2e.sh. Same interface, no network: it
# records how it was called, so the test can prove the token came through the environment and never as an argument.
set -eu
cd "$(dirname "$0")"
{
  printf 'args:'
  printf ' %q' "$@"
  printf '\ntoken-in-environment: %s\nuid: %s\n' "${ACTIONS_RUNNER_INPUT_TOKEN:+yes}" "$(id -u)"
} >>.config-log
if [ "$(id -u)" = 0 ]; then
  echo 'Must not run with sudo'
  exit 1
fi
if [ -z "${ACTIONS_RUNNER_INPUT_TOKEN:-}" ]; then
  echo 'no token in ACTIONS_RUNNER_INPUT_TOKEN'
  exit 1
fi
if [ "${1:-}" = remove ]; then
  rm -f .runner .credentials
  echo 'Runner removed successfully'
  exit 0
fi
url='' name='' labels=''
while [ $# -gt 0 ]; do
  case $1 in
    --url) url=$2 && shift ;;
    --name) name=$2 && shift ;;
    --labels) labels=$2 && shift ;;
    --work | --runnergroup) shift ;;
    --unattended | --replace) ;;
    *)
      echo "unknown option: $1"
      exit 1
      ;;
  esac
  shift
done
if [ -z "$url" ] || [ -z "$name" ]; then
  echo 'missing --url or --name'
  exit 1
fi
printf '{"agentName":"%s","gitHubUrl":"%s","labels":"%s","workFolder":"_work"}\n' "$name" "$url" "$labels" >.runner
echo '{}' >.credentials
echo 'LANG=C.UTF-8' >.env
echo 'Runner successfully added'
