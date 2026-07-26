#!/usr/bin/env bash
#
# run.sh — reproducible TLC driver for the OpenRaft TLA+ specs.
#
# Usage:
#   ./run.sh fast      # quick bounded gate (small state spaces) — for CI-per-PR
#   ./run.sh full      # full bounds as reported in README — for scheduled CI
#   ./run.sh negative  # ONLY the deliberately-broken spec (must be violated)
#   ./run.sh <Model>   # run a single named MC model (e.g. ./run.sh MCElectionAdv)
#
# Environment:
#   TLA_TOOLS   path to tla2tools.jar  (default: ./tla2tools.jar, then
#               $HOME/bin/tla2tools.jar)
#   JAVA_OPTS   extra JVM flags        (default: -XX:+UseParallelGC)
#
# Exit status: 0 if every model behaved as expected (positives clean, the
# negative test violated), non-zero otherwise. Safe for `set -e` CI gates.
#
# Pinned toolchain these bounds/counts were recorded on:
#   TLC   2026.07.18 (tla2tools rev 30cc360)
#   Java  OpenJDK 21
# Other TLC/Java versions should reproduce the same PASS/FAIL verdicts; exact
# state counts may vary slightly across TLC releases.

set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$here"

# --- locate tla2tools.jar --------------------------------------------------
JAR="${TLA_TOOLS:-}"
if [[ -z "$JAR" ]]; then
    if   [[ -f "$here/tla2tools.jar" ]]; then JAR="$here/tla2tools.jar"
    elif [[ -f "$HOME/bin/tla2tools.jar" ]]; then JAR="$HOME/bin/tla2tools.jar"
    fi
fi
if [[ -z "$JAR" || ! -f "$JAR" ]]; then
    echo "ERROR: tla2tools.jar not found. Set TLA_TOOLS=/path/to/tla2tools.jar" >&2
    echo "       Download: https://github.com/tlaplus/tlaplus/releases" >&2
    exit 2
fi

JAVA_OPTS="${JAVA_OPTS:--XX:+UseParallelGC}"

# --- model lists -----------------------------------------------------------
# Positive models: must complete with NO invariant violation.
FAST_MODELS=(
    MCVoteOrderingAdv
    MCElectionAdv
    MCElectionStd
    MCMembership
    MCMembershipOrdered
    MCLogReplicationFast
    MCLogReplicationAEFast
)
FULL_MODELS=(
    MCVoteOrderingAdv
    MCElectionAdv
    MCElectionStd
    MCMembership
    MCMembershipOrdered
    MCLogReplication
    MCLogReplicationAE
)
# Expected-violation models: each MUST report a violation of a SPECIFIC named
# invariant — a clean run means the checker (or invariant) has gone blind.
# Format: "ModelName:InvariantName".
#
#  - MCLogReplicationBroken: the planted-defect negative test (see module
#    header). Proves the checker catches the log-monotonicity failure class.
#  - MCVoteOrderingStd: DOCUMENTED expected result — vote ordering ALONE, with
#    no quorum intersection, cannot prevent incomparable committed votes in
#    standard mode. Election.tla (with quorums) then shows it holds. See
#    INVARIANTS.md and README "Standard Mode" note.
EXPECTED_VIOLATIONS=(
    "MCLogReplicationBroken:Inv_LogLidMonotonic"
    "MCVoteOrderingStd:NoIncomparableCommittedVotes"
)

# --- run helpers -----------------------------------------------------------
run_tlc() {  # $1 = model name; prints TLC output to a temp log, echoes path
    local model="$1" log
    log="$(mktemp "${TMPDIR:-/tmp}/tlc.${model}.XXXXXX.log")"
    java $JAVA_OPTS -cp "$JAR" tlc2.TLC -deadlock "$model" >"$log" 2>&1
    echo "$log"
}

# Positive: expect a clean run. Returns 0 on clean, 1 on violation/error.
check_positive() {
    local model="$1" log rc
    printf '  %-26s ' "$model"
    log="$(run_tlc "$model")"
    if grep -qE "Invariant .* is violated|Error: " "$log"; then
        echo "FAIL (violation/error)"
        grep -E "Invariant .* is violated|Error: " "$log" | head -3 | sed 's/^/      /'
        rc=1
    elif grep -qE "Model checking completed. No error has been found" "$log"; then
        local n; n="$(grep -oE "[0-9]+ distinct states found" "$log" | head -1)"
        echo "pass (${n:-completed})"
        rc=0
    else
        echo "FAIL (no completion marker — timeout?)"
        tail -3 "$log" | sed 's/^/      /'
        rc=1
    fi
    rm -f "$log"
    return $rc
}

# Expected-violation: expect a violation of a SPECIFIC invariant.
# $1 = model, $2 = invariant name. Returns 0 if that invariant is violated.
check_expected_violation() {
    local model="$1" inv="$2" log rc
    printf '  %-26s ' "$model (want $inv)"
    log="$(run_tlc "$model")"
    if grep -qE "Invariant ${inv} is violated" "$log"; then
        local n; n="$(grep -oE "[0-9]+ distinct states found" "$log" | head -1)"
        echo "pass (violation caught: ${n:-ok})"
        rc=0
    else
        echo "FAIL (expected $inv violation, did not get it!)"
        tail -5 "$log" | sed 's/^/      /'
        rc=1
    fi
    rm -f "$log"
    return $rc
}

# Look up the expected-violation invariant for a model, or "" if none.
expected_inv_for() {
    local model="$1" entry
    for entry in "${EXPECTED_VIOLATIONS[@]}"; do
        [[ "${entry%%:*}" == "$model" ]] && { echo "${entry#*:}"; return; }
    done
    echo ""
}

cleanup_artifacts() {
    rm -f "$here"/*_TTrace_*.tla "$here"/*_TTrace_*.bin "$here"/*.st "$here"/*.fp \
          "$here"/*.dot "$here"/*.out 2>/dev/null
    rm -rf "$here"/states 2>/dev/null
}

# --- main ------------------------------------------------------------------
mode="${1:-fast}"
fails=0

echo "TLC: $(java -cp "$JAR" tlc2.TLC 2>&1 | grep -oE 'Version [0-9.]+.*' | head -1)"
echo "JAR: $JAR"
echo

case "$mode" in
    fast)
        echo "== FAST lane (bounded gate) =="
        for m in "${FAST_MODELS[@]}"; do check_positive "$m" || ((fails++)); done
        check_expected_violation MCLogReplicationBroken Inv_LogLidMonotonic || ((fails++))
        check_expected_violation MCVoteOrderingStd NoIncomparableCommittedVotes || ((fails++))
        ;;
    full)
        echo "== FULL lane (README bounds) =="
        for m in "${FULL_MODELS[@]}"; do check_positive "$m" || ((fails++)); done
        check_expected_violation MCLogReplicationBroken Inv_LogLidMonotonic || ((fails++))
        check_expected_violation MCVoteOrderingStd NoIncomparableCommittedVotes || ((fails++))
        ;;
    negative)
        check_expected_violation MCLogReplicationBroken Inv_LogLidMonotonic || ((fails++))
        ;;
    *)
        # single named model; if it's an expected-violation model, score inversely
        inv="$(expected_inv_for "$mode")"
        if [[ -n "$inv" ]]; then
            check_expected_violation "$mode" "$inv" || ((fails++))
        else
            check_positive "$mode" || ((fails++))
        fi
        ;;
esac

cleanup_artifacts
echo
if (( fails == 0 )); then
    echo "ALL MODELS BEHAVED AS EXPECTED."
    exit 0
else
    echo "$fails MODEL(S) DID NOT BEHAVE AS EXPECTED."
    exit 1
fi
