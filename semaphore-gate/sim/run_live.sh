#!/usr/bin/env bash
# Stage 1 of live rounds: the Sentry in a process of its own, the GPU
# simulated, UDP on this machine. Builds sim_live, and runs it against
# sentry/dblv_live (built by ../sentry/build.sh).
#
# Usage:   sim/run_live.sh [ROUNDS]
#
# Checks the protocol and the code, not the GPU: the simulated GPU's own
# time is a thread waking up, nothing like a real GPU's.

set -uo pipefail

sim="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
top="$(dirname "$sim")"
sentry="$(dirname "$top")/sentry"
build="${SENTRY_BUILD_DIR:-$HOME/dblv-build}"
live="$build/sentry/dblv_live"
rounds="${1:-2000}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

[ -x "$live" ] || { echo "error: build ../sentry first (./build.sh)" >&2; exit 2; }

mkdir -p "$work/include/linux/sched"
for header in uvm_global.h uvm_common.h uvm_hal.h uvm_push.h uvm_test.h uvm_va_space.h \
              uvm_mem.h uvm_rm_mem.h uvm_types.h uvm_ioctl.h uvm_channel.h uvm_conf_computing.h \
              linux/delay.h linux/ktime.h linux/mutex.h linux/random.h linux/sched/signal.h linux/uaccess.h; do
    echo '#include "uvm_stubs.h"' > "$work/include/$header"
done

echo "== building sim_live"
gcc -O2 -g -Wall -Wextra -Werror -Wno-unused-function -Wno-unused-variable -D__KERNEL__ -DSIM_LIVE \
    -I"$work/include" -I"$sim" -I"$top" -I"$sentry" \
    -o "$work/sim_live" "$top/uvm_dblv_gate_test.c" "$sim/sim_gpu.c" "$sim/sim_live.c" \
    "$top/live_link.c" "$sentry/nv_keys.c" -lcrypto -lpthread || exit 1

failures=0
ok()  { echo "    ok    $1"; }
bad() { echo "    FAIL  $1"; failures=$((failures + 1)); }

head -c 32 /dev/urandom > "$work/key"
port=$((20000 + RANDOM % 20000))

echo "1. $rounds live rounds, strict, on channel 8"
"$work/sim_live" "$work/key" 8 --port "$port" > "$work/host.log" 2>&1 &
host=$!
sleep 0.5
"$live" "$work/key" 8 --port "$port" --rounds "$rounds" --gap-us 20 --out "$work/rounds.csv" > "$work/sentry.log" 2>&1
sentry_code=$?
wait "$host"
host_code=$?
sed 's/^/    sentry: /' "$work/sentry.log" | tail -9
grep "^sim_live:" "$work/host.log" | sed 's/^/    host:   /'
[ "$sentry_code" -eq 0 ] && grep -q "answers that check: $rounds" "$work/sentry.log" \
    && ok "the Sentry sealed $rounds nonces for the IVs the host posted, and every answer checks" \
    || bad "the Sentry's run failed (exit $sentry_code)"
[ "$host_code" -eq 0 ] && ok "the host ran every round on the Sentry's nonce, none flagged" || bad "the host's run failed (exit $host_code)"
[ "$(wc -l < "$work/rounds.csv")" -eq $((rounds + 1)) ] && ok "one line a round in the Sentry's record" || bad "the Sentry's record is short"

echo "2. the Sentry seals with the wrong channel's key"
port=$((port + 1))
"$work/sim_live" "$work/key" 8 --port "$port" --timeout-ms 300 > "$work/host2.log" 2>&1 &
host=$!
sleep 0.5
"$live" "$work/key" 7 --port "$port" --rounds 5 --timeout-ms 1000 > "$work/sentry2.log" 2>&1
sentry_code=$?
wait "$host"
host_code=$?
[ "$sentry_code" -ne 0 ] && grep -q "answers that check: 0" "$work/sentry2.log" \
    && ok "no answer checks: the GPU could not open the nonce" || bad "the Sentry should have failed (exit $sentry_code)"
[ "$host_code" -ne 0 ] && grep -q "the test ran 1 of 5 rounds" "$work/host2.log" \
    && ok "the host's run stops at the first round" || bad "the host's run should stop at once: $(grep '^sim_live:' "$work/host2.log")"

echo "3. a Sentry that never comes"
port=$((port + 1))
"$work/sim_live" "$work/key" 8 --port "$port" --wait-s 1 > "$work/host3.log" 2>&1
host_code=$?
[ "$host_code" -ne 0 ] && grep -q "no HELLO from a Sentry" "$work/host3.log" \
    && ok "the host gives up before any round is queued" || bad "the host should give up: $(cat "$work/host3.log")"

echo "4. step 4, the plain doorbell: no keys, 200 rounds"
port=$((port + 1))
"$work/sim_live" --plain --port "$port" > "$work/host4.log" 2>&1 &
host=$!
sleep 0.5
"$live" --plain --port "$port" --rounds 200 --gap-us 20 > "$work/sentry4.log" 2>&1
sentry_code=$?
wait "$host"
host_code=$?
[ "$sentry_code" -eq 0 ] && grep -q "answers that check: 200" "$work/sentry4.log" && grep -q "^plain: no keys" "$work/sentry4.log" \
    && ok "the Sentry sent 200 nonces in the clear, and every answer is its nonce" \
    || bad "the plain Sentry's run failed (exit $sentry_code)"
[ "$host_code" -eq 0 ] && ok "the host ran every plain round on the Sentry's nonce, none flagged" \
    || bad "the plain host's run failed: $(grep '^sim_live:' "$work/host4.log")"

echo "5. a plain Sentry against a host that expects keys"
port=$((port + 1))
"$work/sim_live" "$work/key" 8 --port "$port" --timeout-ms 300 > "$work/host5.log" 2>&1 &
host=$!
sleep 0.5
"$live" --plain --port "$port" --rounds 3 --timeout-ms 1000 > "$work/sentry5.log" 2>&1
sentry_code=$?
wait "$host"
[ "$sentry_code" -ne 0 ] && grep -q "answers that check: 0" "$work/sentry5.log" \
    && ok "no answer checks: a nonce in the clear is not one the GPU can open" || bad "the plain Sentry should have failed (exit $sentry_code)"

echo "6. the runner's hello, a READY, a nonce twice over and an answer lost on the way"
port=$((port + 1))
front=$((port + 1000))
"$work/sim_live" "$work/key" 8 --port "$port" > "$work/host6.log" 2>&1 &
host=$!
python3 "$sim/udp_drop.py" "$front" "$port" hello ready:3 nonce:5 nonce:5 answer:7 > "$work/drop6.log" 2>&1 &
relay=$!
for try in $(seq 50); do grep -q listening "$work/drop6.log" && break; sleep 0.1; done
"$live" "$work/key" 8 --port "$front" --rounds 12 --gap-us 20 --out "$work/rounds6.csv" > "$work/sentry6.log" 2>&1
sentry_code=$?
wait "$host"
host_code=$?
wait "$relay"
relay_code=$?
[ "$relay_code" -eq 0 ] && grep -q "udp_drop: lost answer:7 hello nonce:5 nonce:5 ready:3$" "$work/drop6.log" \
    && grep -q "sent again with other bytes: none$" "$work/drop6.log" \
    && ok "the relay lost each of the five, and every message sent again was the same bytes as the first time" \
    || bad "the relay (exit $relay_code): $(tr '\n' ' ' < "$work/drop6.log")"
marked="$(awk -F, 'NR > 1 && $19 == 1 { printf "%s ", $1 }' "$work/rounds6.csv")"
[ "$sentry_code" -eq 0 ] && grep -q "rounds: 12 of 12, answers that check: 12" "$work/sentry6.log" \
    && [[ " $marked" == *" 5 "* && " $marked" == *" 7 "* ]] \
    && ok "all 12 answers check, and the record marks rounds 5 and 7 as resent" \
    || bad "the Sentry's run with lost messages (exit $sentry_code; resent: $marked): $(grep -E '^rounds|sent again|no answer|never posted' "$work/sentry6.log" | tr '\n' ' ')"
[ "$host_code" -eq 0 ] && grep -Eq "READY ([3-9]|[1-9][0-9]+) times, an answer [1-9][0-9]* times" "$work/host6.log" \
    && ok "the host ran every round, none flagged: it said READY again at least three times and sent an answer again" \
    || bad "the host's run with lost messages (exit $host_code): $(grep '^sim_live:' "$work/host6.log" | tr '\n' ' ')"

echo "7. a Sentry whose gap outlasts the runner's wait to say READY again"
port=$((port + 1))
"$work/sim_live" "$work/key" 8 --port "$port" > "$work/host7.log" 2>&1 &
host=$!
sleep 0.5
"$live" "$work/key" 8 --port "$port" --rounds 3 --gap-us 450000 > "$work/sentry7.log" 2>&1
sentry_code=$?
wait "$host"
host_code=$?
[ "$sentry_code" -eq 0 ] && [ "$host_code" -eq 0 ] && grep -q "answers that check: 3" "$work/sentry7.log" \
    && grep -Eq "READY [1-9][0-9]* times, an answer [01] times" "$work/host7.log" \
    && ! grep -Eq "the nonce was sent again in [23] rounds" "$work/sentry7.log" \
    && ok "READYs said again during the gap are not taken for lost nonces" \
    || bad "the slow Sentry's run (exit $sentry_code, host $host_code): $(grep -E '^rounds|sent again|no answer' "$work/sentry7.log" | tr '\n' ' ') $(grep 'sent again' "$work/host7.log")"

echo "8. the last round's answer lost: nothing follows it, and the run does not pass"
port=$((port + 1))
front=$((port + 1000))
"$work/sim_live" "$work/key" 8 --port "$port" > "$work/host8.log" 2>&1 &
host=$!
python3 "$sim/udp_drop.py" "$front" "$port" answer:4 > "$work/drop8.log" 2>&1 &
relay=$!
for try in $(seq 50); do grep -q listening "$work/drop8.log" && break; sleep 0.1; done
"$live" "$work/key" 8 --port "$front" --rounds 4 --gap-us 20 > "$work/sentry8.log" 2>&1
sentry_code=$?
wait "$host"
wait "$relay"
[ "$sentry_code" -ne 0 ] && grep -q "round 4: no answer" "$work/sentry8.log" \
    && grep -q "rounds: 3 of 4, answers that check: 3" "$work/sentry8.log" && grep -q "^FAIL$" "$work/sentry8.log" \
    && ok "an answer that never came is not counted: 3 of 4, and FAIL" \
    || bad "the Sentry should have failed (exit $sentry_code): $(grep -E '^round|sent again|^PASS|^FAIL' "$work/sentry8.log" | tr '\n' ' ')"

echo
[ "$failures" -eq 0 ] && echo "all checks passed" || echo "$failures checks FAILED"
exit $((failures != 0))
