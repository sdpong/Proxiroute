#!/bin/bash
# The fail closed experiment of round 46.
#
# The question it answers: when every resolver that speaks tls is unreachable,
# do the names go out in plain text?
#
# The answer has to be measured, not read in the code. So the door is closed
# for real, the names are asked for real, and the packets are looked at.
#
# Three windows, one instrument, back to back:
#
#   A - the door is open    (baseline)
#   B - the door is closed  (every resolver that speaks tls is blocked)
#   C - the door is open again (the way back is proved)
#
# The rule goes into an anchor of its own and comes out again inside this
# script, whatever happens in between: the trap at the bottom is the only way
# the door is opened again, so a run that dies in the middle still leaves the
# machine the way it found it.
#
# The rule of the system is never touched. The main ruleset has
#   anchor "com.apple/*" all
# in it, so an anchor of our own is called by it, and it is ours alone.
#
# The six addresses that are blocked are the union of the two lists of
# resolvers of this machine:
#
#   extension: DNSOverTLS.direct (223.5.5.5, 223.6.6.6, 1.12.12.12) and the
#              resolvers of the policy (223.5.5.5, 8.8.8.8, 1.1.1.1, 9.9.9.9)
#   app:       the resolvers of the policy (223.5.5.5, 8.8.8.8, 1.1.1.1, 9.9.9.9)
#
# Blocking only three of them leaves the door open, and the experiment then
# measures a state that does not exist.
#
# usage: pr46_failclosed_experiment.sh [seconds per phase] [out folder]
#   it needs the root rights: the rule of pf does.
#   run it like this:
#     osascript -e 'do shell script "/path/to/pr46_failclosed_experiment.sh 180" with administrator privileges'
set -u
export PATH="/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

SECONDS_PER_PHASE="${1:-180}"
OUT="${2:-/tmp/pr46/run}"
ANCHOR="com.apple/pr46block"
OWN_IP="$(ipconfig getifaddr en0 2>/dev/null || echo unknown)"
# the two names the probe asks for: one that exists, one that nobody knows
NAME_REAL="www.apple.com"
NAME_FAKE="bbbbbbbbbbbbbbbb"

mkdir -p "$OUT/logs"
rm -f "$OUT"/*.pcap "$OUT"/probes_*.txt "$OUT"/marks_*.txt "$OUT"/owners_*.txt

cleanup() {
  pfctl -a "$ANCHOR" -F all >/dev/null 2>&1
  echo "=== the door is open again ==="
  pfctl -a "$ANCHOR" -sr 2>&1 | grep -v "ALTQ\|No ALTQ" | head -3
}
trap cleanup EXIT INT TERM

say() { echo "[$(date '+%H:%M:%S')] $*"; }

# the rule that closes the door
RULES="$OUT/block.pf"
cat > "$RULES" <<'RULE'
# The door of the encrypted way is closed: no resolver that speaks tls can be
# reached from this machine while this rule is in place.
block out proto tcp to 223.5.5.5 port 853
block out proto tcp to 223.6.6.6 port 853
block out proto tcp to 1.12.12.12 port 853
block out proto tcp to 8.8.8.8 port 853
block out proto tcp to 1.1.1.1 port 853
block out proto tcp to 9.9.9.9 port 853
RULE

# are the resolvers that speak tls reachable?
door_state() {
  local ip
  for ip in 223.5.5.5 223.6.6.6 1.12.12.12 8.8.8.8 1.1.1.1 9.9.9.9; do
    printf "%-14s " "$ip"
    if nc -z -G 3 "$ip" 853 >/dev/null 2>&1; then echo "open"; else echo "closed"; fi
  done
}

# one phase: the capture, the probes, the owners of the sockets to port 53
#
# $1 = the name of the phase, $2 = the seconds, $3 = the pcap file
phase() {
  local tag="$1" secs="$2" cap="$3"
  say "phase $tag opens"
  date "+%H:%M:%S" > "$OUT/marks_$tag.txt"
  echo "start_epoch $(date +%s)" >> "$OUT/marks_$tag.txt"
  echo "own_ip $OWN_IP" >> "$OUT/marks_$tag.txt"

  # The capture holds port 53 (dns in plain text, both ways) and port 853
  # (dns over tls). No mac address and no ip address of this machine is in
  # the filter: the machine changes network, and a filter that names it is a
  # filter that breaks without saying so.
  ( tcpdump -i en0 -n -s 0 -U -e -w "$cap" \
      'port 53 or port 853' >/dev/null 2>&1 & echo $! > "$OUT/tcp.pid" )
  sleep 1

  local end_ts=$(( $(date +%s) + secs ))
  while [ "$(date +%s)" -lt "$end_ts" ]; do
    for name in "$NAME_REAL" "$NAME_FAKE"; do
      local out status time answers
      out=$(dig @"$OWN_IP" "$name" A +tries=1 +time=20 2>&1)
      status=$(echo "$out" | sed -n 's/.*status: \([A-Z]*\).*/\1/p' | head -1)
      time=$(echo "$out" | sed -n 's/;; Query time: \([0-9]*\) msec.*/\1/p' | head -1)
      answers=$(echo "$out" | grep -c "^$name\." || true)
      echo "$(date '+%H:%M:%S') phase=$tag name=$name status=${status:-none} ms=${time:-none} answers=$answers" \
        >> "$OUT/probes_$tag.txt"
    done
    # who is holding a socket to port 53: this is what tells a name of ours
    # apart from a name of another program on this machine
    echo "--- $(date '+%H:%M:%S') ---" >> "$OUT/owners_$tag.txt"
    lsof -nP -iUDP 2>/dev/null | grep -E -- '->.*:53$' >> "$OUT/owners_$tag.txt"
    sleep 7
  done

  kill -9 "$(cat "$OUT/tcp.pid")" 2>/dev/null
  sleep 2
  echo "end_epoch $(date +%s)" >> "$OUT/marks_$tag.txt"
  date "+%H:%M:%S" >> "$OUT/marks_$tag.txt"
  say "phase $tag closes"
}

# one phase: the door of the app is asked, and nothing else
#
# The door is on the loopback, and its port is not fixed: it is chosen when
# the app starts, so the port is looked for every time. The door is what the
# terminals of the network ask, and it has only one road: the resolvers that
# speak tls. When that road is closed, the door has nothing to say.
#
# The time of the question is measured here and not taken from dig: dig says
# nothing about the time it waited when there was no answer at all, and the
# time it waited is exactly what this phase is about.
door_phase() {
  local tag="$1" secs="$2" cap="$3"
  say "phase $tag opens"
  date "+%H:%M:%S" > "$OUT/marks_$tag.txt"
  echo "start_epoch $(date +%s)" >> "$OUT/marks_$tag.txt"
  echo "own_ip $OWN_IP" >> "$OUT/marks_$tag.txt"

  ( tcpdump -i en0 -n -s 0 -U -e -w "$cap" \
      'port 53 or port 853' >/dev/null 2>&1 & echo $! > "$OUT/tcp.pid" )
  sleep 1

  local end_ts=$(( $(date +%s) + secs ))
  while [ "$(date +%s)" -lt "$end_ts" ]; do
    local door_port
    door_port=$(lsof -nP -a -p "$(pgrep -f 'ProxiRoute.app/Contents/MacOS' | head -1)" \
                -iUDP 2>/dev/null | grep '127\.0\.0\.1:' | head -1 \
                | sed -E 's/.*127\.0\.0\.1:([0-9]+).*/\1/')
    if [ -z "$door_port" ]; then
      echo "$(date '+%H:%M:%S') phase=$tag name=door:- status=none ms=none answers=0 door=notfound" \
        >> "$OUT/probes_$tag.txt"
    else
      for name in "$NAME_REAL" "$NAME_FAKE"; do
        local out status qtime answers started ended
        started=$(perl -MTime::HiRes -e 'printf "%.0f", Time::HiRes::time()*1000')
        out=$(dig @127.0.0.1 -p "$door_port" "$name" A +tries=1 +time=5 2>&1)
        ended=$(perl -MTime::HiRes -e 'printf "%.0f", Time::HiRes::time()*1000')
        status=$(echo "$out" | sed -n 's/.*status: \([A-Z]*\).*/\1/p' | head -1)
        qtime=$(echo "$out" | sed -n 's/;; Query time: \([0-9]*\) msec.*/\1/p' | head -1)
        answers=$(echo "$out" | grep -c "^$name\." || true)
        echo "$(date '+%H:%M:%S') phase=$tag name=door:$name status=${status:-none} ms=$((ended-started)) answers=$answers qtime=${qtime:-none} door=$door_port" \
          >> "$OUT/probes_$tag.txt"
      done
    fi
    sleep 2
  done

  kill -9 "$(cat "$OUT/tcp.pid")" 2>/dev/null
  sleep 2
  echo "end_epoch $(date +%s)" >> "$OUT/marks_$tag.txt"
  date "+%H:%M:%S" >> "$OUT/marks_$tag.txt"
  say "phase $tag closes"
}

# the logs of the extension and of the app, cut by the marks of the run
collect_logs() {
  local tag="$1"
  local marks="$OUT/marks_$tag.txt"
  [ -f "$marks" ] || return 0
  local start end
  start=$(date -r "$(grep '^start_epoch' "$marks" | awk '{print $2}')" "+%Y-%m-%d %H:%M:%S")
  end=$(date -r "$(grep '^end_epoch' "$marks" | awk '{print $2}')" "+%Y-%m-%d %H:%M:%S")
  log show --start "$start" --end "$end" \
    --predicate 'subsystem == "com.sdpong.proxiroute.extension"' \
    --style compact > "$OUT/logs/ext_$tag.log" 2>/dev/null
  log show --start "$start" --end "$end" \
    --predicate 'subsystem == "com.sdpong.proxiroute.app"' \
    --style compact > "$OUT/logs/app_$tag.log" 2>/dev/null
}

say "who am i: $(id -u) (0 means the rule really was allowed to be put in place)"
say "the machine: $OWN_IP"
say "=== the rule that closes the door ==="
cat "$RULES"

# ---------------------------------------------------------------- phase A
phase A "$SECONDS_PER_PHASE" "$OUT/A.pcap"
collect_logs A
say "phase A is done"

# ---------------------------------------------------------------- phase B
say "the rule goes in"
pfctl -a "$ANCHOR" -f "$RULES" 2>&1 | grep -v "ALTQ\|No ALTQ"
echo "=== what is in the anchor ==="
pfctl -a "$ANCHOR" -sr 2>&1 | grep -v "ALTQ\|No ALTQ"
echo "=== is the door really closed? ==="
door_state

phase B "$SECONDS_PER_PHASE" "$OUT/B.pcap"
collect_logs B
say "phase B is done"

# ---------------------------------------------------------------- phase D
# The door of the app is asked while the road of the resolvers that speak
# tls is still closed. The rule is still in place, and the door is asked
# directly on the loopback.
door_phase D 150 "$OUT/D.pcap"
collect_logs D
say "phase D is done"

# ---------------------------------------------------------------- phase C
say "the rule comes out"
cleanup
trap - EXIT INT TERM
echo "=== is the door open again? ==="
door_state

phase C 60 "$OUT/C.pcap"
collect_logs C
say "phase C is done"

say "who am i at the end: $(id -u)"
say "the anchor is empty: $(pfctl -a "$ANCHOR" -sr 2>&1 | grep -v 'ALTQ\|No ALTQ' | wc -l | tr -d ' ') rule(s) left"
echo "=== the numbers are in $OUT (probes_*.txt, marks_*.txt, logs/) ==="
