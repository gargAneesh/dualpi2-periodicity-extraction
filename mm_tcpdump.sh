#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PERIOD_FINDER="${SCRIPT_DIR}/period_finder.py"

if [[ ! -f "${PERIOD_FINDER}" ]]; then
  echo "[!] Missing period finder: ${PERIOD_FINDER}"
  exit 1
fi

if [[ -z "${MAHIMAHI_TRACE:-}" ]]; then
  echo "[!] Set MAHIMAHI_TRACE to a valid mahimahi trace file path."
  exit 1
fi

if [[ ! -f "${MAHIMAHI_TRACE}" ]]; then
  echo "[!] MAHIMAHI_TRACE does not exist: ${MAHIMAHI_TRACE}"
  exit 1
fi

BASE_OUTDIR="${BASE_OUTDIR:-${SCRIPT_DIR}/runs}"
RUN_TS="$(date +%Y%m%d_%H%M%S)"
RUN_DIR="${BASE_OUTDIR}/mm_tcpdump_${RUN_TS}"
mkdir -p "${RUN_DIR}"

OUTFILE="${RUN_DIR}/mm_tcpdump_${RUN_TS}.log"
RESULT_JSON="${RUN_DIR}/mm_tcpdump_${RUN_TS}_period.json"

TCPDUMP_COUNT="${TCPDUMP_COUNT:-6000}"
IPERF_DURATION="${IPERF_DURATION:-10}"
TCPDUMP_TS_PRECISION="${TCPDUMP_TS_PRECISION:---time-stamp-precision=nano}"
IPERF_FQ_RATE="${IPERF_FQ_RATE:-}"
IPERF_BITRATE="${IPERF_BITRATE:-}"
TCPDUMP_TIMEOUT_S="${TCPDUMP_TIMEOUT_S:-$((IPERF_DURATION + 8))}"

PERIOD_SEARCH_MIN_MS="${PERIOD_SEARCH_MIN_MS:-0.5}"
PERIOD_SEARCH_MAX_MS="${PERIOD_SEARCH_MAX_MS:-3.0}"
PERIOD_BIN_US="${PERIOD_BIN_US:-50}"
PERIOD_MIN_SCORE="${PERIOD_MIN_SCORE:-0.03}"
HARMONIC_SCORE_RATIO="${HARMONIC_SCORE_RATIO:-0.9}"

export OUTFILE TCPDUMP_COUNT IPERF_DURATION TCPDUMP_TS_PRECISION IPERF_FQ_RATE IPERF_BITRATE TCPDUMP_TIMEOUT_S

iperf3 -s -p 5201 >/dev/null 2>&1 &
SERVER_PID=$!
trap 'if [[ -n "${SERVER_PID:-}" ]] && kill -0 "${SERVER_PID}" 2>/dev/null; then kill "${SERVER_PID}" || true; fi' EXIT INT TERM

mm-link --uplink-queue=dualPI2 "${MAHIMAHI_TRACE}" "${MAHIMAHI_TRACE}" -- bash -lc '
  set -euo pipefail
  trap "kill \$(jobs -p) 2>/dev/null || true" EXIT

  sleep 0.5
  sudo sysctl -w net.ipv4.tcp_ecn=3 >/dev/null
  sudo sysctl -w net.ipv4.tcp_congestion_control=prague >/dev/null

  if [[ -n "${IPERF_BITRATE:-}" ]]; then
    iperf3 -c "$MAHIMAHI_BASE" -p 5201 -C prague -t "$IPERF_DURATION" -b "$IPERF_BITRATE" >/dev/null 2>&1 &
  elif [[ -n "${IPERF_FQ_RATE:-}" ]]; then
    iperf3 -c "$MAHIMAHI_BASE" -p 5201 -C prague -t "$IPERF_DURATION" --fq-rate "$IPERF_FQ_RATE" >/dev/null 2>&1 &
  else
    iperf3 -c "$MAHIMAHI_BASE" -p 5201 -C prague -t "$IPERF_DURATION" >/dev/null 2>&1 &
  fi
  CLIENT_PID=$!

  PAYLOAD_FILTER="((ip[2:2] - ((ip[0] & 0x0f) << 2) - ((tcp[12] & 0xf0) >> 2)) > 0)"
  FLOW_FILTER="tcp and src host 10.0.0.2 and dst host $MAHIMAHI_BASE and dst port 5201 and $PAYLOAD_FILTER"

  sudo timeout --signal=INT --kill-after=2 "$TCPDUMP_TIMEOUT_S" \
    tcpdump $TCPDUMP_TS_PRECISION -l -n -ttt -c "$TCPDUMP_COUNT" "$FLOW_FILTER" > "$OUTFILE" || true

  kill -INT "$CLIENT_PID" 2>/dev/null || true
  wait "$CLIENT_PID" 2>/dev/null || true
'

kill -INT "${SERVER_PID}" 2>/dev/null || true
wait "${SERVER_PID}" 2>/dev/null || true

python3 "${PERIOD_FINDER}" \
  --input "${OUTFILE}" \
  --output-json "${RESULT_JSON}" \
  --period-search-min-ms "${PERIOD_SEARCH_MIN_MS}" \
  --period-search-max-ms "${PERIOD_SEARCH_MAX_MS}" \
  --period-bin-us "${PERIOD_BIN_US}" \
  --period-min-score "${PERIOD_MIN_SCORE}" \
  --harmonic-score-ratio "${HARMONIC_SCORE_RATIO}" >/dev/null

echo "[+] run dir: ${RUN_DIR}"
echo "[+] tcpdump log: ${OUTFILE}"
echo "[+] period result: ${RESULT_JSON}"
