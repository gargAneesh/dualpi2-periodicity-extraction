#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNS_ROOT="${RUNS_ROOT:-${SCRIPT_DIR}/runs}"
SWEEP_TS="$(date +%Y%m%d_%H%M%S)"
SWEEP_DIR="${RUNS_ROOT}/extreme_rate_bw_sweep_${SWEEP_TS}"
mkdir -p "${SWEEP_DIR}"

SUMMARY_CSV="${SWEEP_DIR}/summary.csv"
echo "path,rate_label,send_rate,bandwidth_label,scenario,view,is_reliable,period_ms,score,chosen_reason,num_events" > "${SUMMARY_CSV}"

NS_SETUP_SCRIPT="${NS_SETUP_SCRIPT:-$HOME/moment_lab/Scripts/ns_setup.sh}"
TRACE_12="/home/aneesh/moment_lab/mahimahi/traces/fixed-12mbps.trace"
TRACE_50="/home/aneesh/moment_lab/mahimahi/traces/fixed-50mbps.trace"

emit_json_row() {
  local json_path="$1"
  local rate_label="$2"
  local send_rate="$3"
  local bw_label="$4"
  local scenario="$5"
  local view="$6"
  python3 - "$json_path" "$rate_label" "$send_rate" "$bw_label" "$scenario" "$view" >> "${SUMMARY_CSV}" <<'PY'
import json
import sys

path, rate_label, send_rate, bw_label, scenario, view = sys.argv[1:]
with open(path, "r", encoding="utf-8") as f:
    d = json.load(f)

def q(x):
    if x is None:
        return ""
    s = str(x)
    return '"' + s.replace('"', '""') + '"' if "," in s else s

chosen = d.get("chosen") or {}
row = [
    path,
    rate_label,
    send_rate,
    bw_label,
    scenario,
    view,
    int(bool(d.get("is_reliable", False))),
    chosen.get("period_ms", ""),
    chosen.get("combined", ""),
    d.get("chosen_reason", d.get("reason", "")),
    d.get("num_events", ""),
]
print(",".join(q(v) for v in row))
PY
}

run_mm_case() {
  local rate_label="$1"
  local send_rate="$2"
  local bw_label="$3"
  local trace_path="$4"

  local cmd=(bash "${SCRIPT_DIR}/mm_tcpdump.sh")
  if [[ -n "${send_rate}" ]]; then
    IPERF_BITRATE="${send_rate}" \
    MAHIMAHI_TRACE="${trace_path}" \
    BASE_OUTDIR="${SWEEP_DIR}" \
    "${cmd[@]}"
  else
    MAHIMAHI_TRACE="${trace_path}" \
    BASE_OUTDIR="${SWEEP_DIR}" \
    "${cmd[@]}"
  fi

  local run_dir
  run_dir="$(ls -td "${SWEEP_DIR}"/mm_tcpdump_* | awk 'NR==1 {print; exit}')"
  local result_json
  result_json="$(ls -t "${run_dir}"/*_period.json | awk 'NR==1 {print; exit}')"
  emit_json_row "${result_json}" "${rate_label}" "${send_rate:-unlimited}" "${bw_label}" "mahimahi" "ingress"
}

run_ns_case() {
  local rate_label="$1"
  local send_rate="$2"
  local bw_label="$3"
  local htb_rate="$4"

  local cmd=(bash "${SCRIPT_DIR}/ns_tcpdump.sh")
  if [[ -n "${send_rate}" ]]; then
    IPERF_BITRATE="${send_rate}" \
    NS_HTB_RATE="${htb_rate}" \
    NS_SETUP_SCRIPT="${NS_SETUP_SCRIPT}" \
    BASE_OUTDIR="${SWEEP_DIR}" \
    "${cmd[@]}"
  else
    NS_HTB_RATE="${htb_rate}" \
    NS_SETUP_SCRIPT="${NS_SETUP_SCRIPT}" \
    BASE_OUTDIR="${SWEEP_DIR}" \
    "${cmd[@]}"
  fi

  local run_dir
  run_dir="$(ls -td "${SWEEP_DIR}"/ns_tcpdump_* | awk 'NR==1 {print; exit}')"
  local rx_json tx_json
  rx_json="$(ls -t "${run_dir}"/*_receiver_period.json | awk 'NR==1 {print; exit}')"
  tx_json="$(ls -t "${run_dir}"/*_sender_period.json | awk 'NR==1 {print; exit}')"
  emit_json_row "${rx_json}" "${rate_label}" "${send_rate:-unlimited}" "${bw_label}" "kernel" "receiver"
  emit_json_row "${tx_json}" "${rate_label}" "${send_rate:-unlimited}" "${bw_label}" "kernel" "sender"
}

for rate_label in low high; do
  if [[ "${rate_label}" == "low" ]]; then
    send_rate="200K"
  else
    send_rate="2G"
  fi

  run_mm_case "${rate_label}" "${send_rate}" "12mbps" "${TRACE_12}"
  run_ns_case "${rate_label}" "${send_rate}" "12mbps" "12mbit"

  run_mm_case "${rate_label}" "${send_rate}" "50mbps" "${TRACE_50}"
  run_ns_case "${rate_label}" "${send_rate}" "50mbps" "50mbit"
done

echo "[+] sweep dir: ${SWEEP_DIR}"
echo "[+] summary csv: ${SUMMARY_CSV}"
