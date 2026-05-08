#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PERIOD_FINDER="${SCRIPT_DIR}/period_finder.py"

if [[ ! -f "${PERIOD_FINDER}" ]]; then
  echo "[!] Missing period finder: ${PERIOD_FINDER}"
  exit 1
fi

BASE_OUTDIR="${BASE_OUTDIR:-${SCRIPT_DIR}/runs}"
RUN_TS="$(date +%Y%m%d_%H%M%S)"
RUN_DIR="${BASE_OUTDIR}/ns_tcpdump_${RUN_TS}"
mkdir -p "${RUN_DIR}"

PREFIX="ns_tcpdump_${RUN_TS}"
RX_OUTFILE="${RUN_DIR}/${PREFIX}_receiver.log"
TX_OUTFILE="${RUN_DIR}/${PREFIX}_sender.log"
RX_RESULT_JSON="${RUN_DIR}/${PREFIX}_receiver_period.json"
TX_RESULT_JSON="${RUN_DIR}/${PREFIX}_sender_period.json"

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

NS_SETUP_SCRIPT="${NS_SETUP_SCRIPT:-$HOME/moment_lab/Scripts/ns_setup.sh}"
if [[ ! -f "${NS_SETUP_SCRIPT}" ]]; then
  echo "[!] Missing ns setup script: ${NS_SETUP_SCRIPT}"
  echo "    Set NS_SETUP_SCRIPT to your local ns_setup.sh path."
  exit 1
fi

SERVER_PID=""
CLIENT_PID=""
TCPDUMP_RX_PID=""
TCPDUMP_TX_PID=""

cleanup() {
  set +e
  if [[ -n "${CLIENT_PID}" ]] && kill -0 "${CLIENT_PID}" 2>/dev/null; then
    kill -INT "${CLIENT_PID}" 2>/dev/null || true
    wait "${CLIENT_PID}" 2>/dev/null || true
  fi
  if [[ -n "${TCPDUMP_RX_PID}" ]] && kill -0 "${TCPDUMP_RX_PID}" 2>/dev/null; then
    kill -INT "${TCPDUMP_RX_PID}" 2>/dev/null || true
    wait "${TCPDUMP_RX_PID}" 2>/dev/null || true
  fi
  if [[ -n "${TCPDUMP_TX_PID}" ]] && kill -0 "${TCPDUMP_TX_PID}" 2>/dev/null; then
    kill -INT "${TCPDUMP_TX_PID}" 2>/dev/null || true
    wait "${TCPDUMP_TX_PID}" 2>/dev/null || true
  fi
  if [[ -n "${SERVER_PID}" ]] && kill -0 "${SERVER_PID}" 2>/dev/null; then
    kill -INT "${SERVER_PID}" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

bash "${NS_SETUP_SCRIPT}"

sudo ip netns exec ns_r iperf3 -s -p 5201 >/dev/null 2>&1 &
SERVER_PID=$!

PAYLOAD_FILTER="((ip[2:2] - ((ip[0] & 0x0f) << 2) - ((tcp[12] & 0xf0) >> 2)) > 0)"
FLOW_FILTER="tcp and src host 172.20.1.1 and dst host 172.20.1.2 and dst port 5201 and ${PAYLOAD_FILTER}"

sudo ip netns exec ns_r timeout --signal=INT --kill-after=2 "${TCPDUMP_TIMEOUT_S}" \
  tcpdump ${TCPDUMP_TS_PRECISION} -i veth-r -l -n -ttt -c "${TCPDUMP_COUNT}" "${FLOW_FILTER}" > "${RX_OUTFILE}" &
TCPDUMP_RX_PID=$!
sudo ip netns exec ns_s timeout --signal=INT --kill-after=2 "${TCPDUMP_TIMEOUT_S}" \
  tcpdump ${TCPDUMP_TS_PRECISION} -i veth-s -l -n -ttt -c "${TCPDUMP_COUNT}" "${FLOW_FILTER}" > "${TX_OUTFILE}" &
TCPDUMP_TX_PID=$!

sleep 0.5

if [[ -n "${IPERF_BITRATE}" ]]; then
  sudo ip netns exec ns_s iperf3 -C prague -c 172.20.1.2 -p 5201 -t "${IPERF_DURATION}" -b "${IPERF_BITRATE}" >/dev/null 2>&1 &
elif [[ -n "${IPERF_FQ_RATE}" ]]; then
  sudo ip netns exec ns_s iperf3 -C prague -c 172.20.1.2 -p 5201 -t "${IPERF_DURATION}" --fq-rate "${IPERF_FQ_RATE}" >/dev/null 2>&1 &
else
  sudo ip netns exec ns_s iperf3 -C prague -c 172.20.1.2 -p 5201 -t "${IPERF_DURATION}" >/dev/null 2>&1 &
fi
CLIENT_PID=$!

wait "${TCPDUMP_RX_PID}" 2>/dev/null || true
wait "${TCPDUMP_TX_PID}" 2>/dev/null || true

if [[ -n "${CLIENT_PID}" ]] && kill -0 "${CLIENT_PID}" 2>/dev/null; then
  kill -INT "${CLIENT_PID}" 2>/dev/null || true
fi
wait "${CLIENT_PID}" 2>/dev/null || true
if [[ -n "${SERVER_PID}" ]] && kill -0 "${SERVER_PID}" 2>/dev/null; then
  kill -INT "${SERVER_PID}" 2>/dev/null || true
fi
sudo pkill -f "ip netns exec ns_r iperf3 -s -p 5201" 2>/dev/null || true

python3 "${PERIOD_FINDER}" \
  --input "${RX_OUTFILE}" \
  --output-json "${RX_RESULT_JSON}" \
  --period-search-min-ms "${PERIOD_SEARCH_MIN_MS}" \
  --period-search-max-ms "${PERIOD_SEARCH_MAX_MS}" \
  --period-bin-us "${PERIOD_BIN_US}" \
  --period-min-score "${PERIOD_MIN_SCORE}" \
  --harmonic-score-ratio "${HARMONIC_SCORE_RATIO}" >/dev/null

python3 "${PERIOD_FINDER}" \
  --input "${TX_OUTFILE}" \
  --output-json "${TX_RESULT_JSON}" \
  --period-search-min-ms "${PERIOD_SEARCH_MIN_MS}" \
  --period-search-max-ms "${PERIOD_SEARCH_MAX_MS}" \
  --period-bin-us "${PERIOD_BIN_US}" \
  --period-min-score "${PERIOD_MIN_SCORE}" \
  --harmonic-score-ratio "${HARMONIC_SCORE_RATIO}" >/dev/null

echo "[+] run dir: ${RUN_DIR}"
echo "[+] receiver tcpdump log: ${RX_OUTFILE}"
echo "[+] sender tcpdump log: ${TX_OUTFILE}"
echo "[+] receiver period result: ${RX_RESULT_JSON}"
echo "[+] sender period result: ${TX_RESULT_JSON}"
