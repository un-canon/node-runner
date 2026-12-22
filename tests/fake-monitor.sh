#!/bin/bash
# A stand-in for the monitor that node-runner reports to (ADR-0007), for tests/e2e.sh: socat runs it for each HTTPS
# connection, with the request on standard input and the answer going out on standard output. It keeps each request
# in DIR ($1) as N.headers and N.body (N: when it came, in ns), and answers with the HTTP status in DIR/status (200
# when there is none), the body in DIR/answer ({"ok":true} when there is none), and the monitor's clock in a Team-Time
# header (ms since the epoch), moved by the milliseconds in DIR/shift; it answers late by the seconds in DIR/delay.
dir=$1
export LC_ALL=C
id=$(date +%s%N)
length=0
: >"$dir/$id.headers.part"
while IFS= read -r line; do
  line=${line%$'\r'}
  [[ -n $line ]] || break
  printf '%s\n' "$line" >>"$dir/$id.headers.part"
  if [[ ${line,,} =~ ^content-length:\ *([0-9]+)$ ]]; then length=${BASH_REMATCH[1]}; fi
done
body=''
if ((length > 0)); then IFS= read -r -N "$length" body; fi
printf '%s' "$body" >"$dir/$id.body.part"
mv "$dir/$id.headers.part" "$dir/$id.headers"
mv "$dir/$id.body.part" "$dir/$id.body"
sleep "$(cat "$dir/delay" 2>/dev/null || echo 0)"
status=$(cat "$dir/status" 2>/dev/null || echo 200)
shift_ms=$(cat "$dir/shift" 2>/dev/null || echo 0)
answer=$(cat "$dir/answer" 2>/dev/null || echo '{"ok":true}')
printf 'HTTP/1.1 %s Answer\r\nTeam-Time: %s\r\nContent-Type: application/json\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s' \
  "$status" "$(($(date +%s%3N) + shift_ms))" "${#answer}" "$answer"
