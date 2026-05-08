# Periodicity Extraction Test

Minimal repository for the periodicity test, containing only the code needed to
extract a dominant period from packet inter-arrival data.

## Included scripts

- `period_finder.py`: standalone period detector for `tcpdump -ttt` logs.
- `synthetic_period_test.py`: synthetic sanity-check generator using the same detector.
- `mm_tcpdump.sh`: Mahimahi + `iperf3` traffic generation and capture, then period extraction.
- `ns_tcpdump.sh`: netns (`ns_s`/`ns_r`) + `iperf3` traffic generation and dual capture, then period extraction.
- `run_extreme_rate_bandwidth_sweep.sh`: runs low/high send-rate tests across 12/50 Mbps for both paths and writes a summary CSV.

## Detector method

For each candidate period in a configured range:

1. Build packet-count bins from cumulative arrival times.
2. Compute autocorrelation at the lag corresponding to that period.
3. Compute circular phase concentration (`phase_r`) of event times modulo the period.
4. Combine both signals as:

   `combined = 0.5 * max(0, autocorr) + 0.5 * phase_r`

The highest-scoring period is selected, with a harmonic-divisor guard:
if a smaller exact divisor has score within `harmonic_score_ratio`, choose it.

## Usage

Run on a tcpdump delta-time log:

```bash
python3 period_finder.py \
  --input /path/to/capture.log \
  --period-search-min-ms 0.5 \
  --period-search-max-ms 3.0 \
  --period-bin-us 50 \
  --period-min-score 0.03
```

Optional JSON file output:

```bash
python3 period_finder.py --input /path/to/capture.log --output-json result.json
```

Run synthetic sanity checks:

```bash
python3 synthetic_period_test.py --output-json synthetic_results.json
```

Generate traffic and capture logs (Mahimahi):

```bash
export MAHIMAHI_TRACE=/absolute/path/to/trace
bash mm_tcpdump.sh
```

Generate traffic and capture logs (network namespaces):

```bash
export NS_SETUP_SCRIPT=/absolute/path/to/ns_setup.sh
bash ns_tcpdump.sh
```

Control sender rate (TCP pacing target), e.g. very low vs very high:

```bash
IPERF_BITRATE=200K bash mm_tcpdump.sh
IPERF_BITRATE=2G bash ns_tcpdump.sh
```

Run the full low/high x 12/50Mbps sweep:

```bash
bash run_extreme_rate_bandwidth_sweep.sh
```

## Notes

- Input is expected to be `tcpdump -ttt`-style delta timestamps.
- This repo intentionally excludes plotting, queue-delay analysis, and unrelated experiment harness code.
- Traffic scripts require local tooling (`iperf3`, `tcpdump`, `sudo`; plus `mm-link` for Mahimahi runs).
