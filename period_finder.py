#!/usr/bin/env python3
"""Extract dominant packet-arrival periodicity from tcpdump -ttt logs."""

from __future__ import annotations

import argparse
import json
import math
import statistics
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Optional


@dataclass(frozen=True)
class PeriodCandidate:
    lag_bins: int
    period_us: float
    period_ms: float
    autocorr: float
    phase_r: float
    combined: float


@dataclass(frozen=True)
class DetectionResult:
    is_reliable: bool
    chosen_reason: str
    best: PeriodCandidate
    chosen: PeriodCandidate
    second: Optional[PeriodCandidate]
    period_min_score: float
    harmonic_score_ratio: float
    period_bin_us: float
    num_events: int
    num_scored_candidates: int


def parse_ttt_delta_to_us(line: str) -> Optional[float]:
    """Parse the leading tcpdump -ttt delta token into microseconds."""
    token = line.strip().split(" ", 1)[0] if line.strip() else ""
    if not token:
        return None

    try:
        if ":" in token:
            hh, mm, ss = token.split(":")
            seconds = (float(hh) * 3600.0) + (float(mm) * 60.0) + float(ss)
        else:
            seconds = float(token)
    except (ValueError, TypeError):
        return None

    if seconds < 0:
        return None
    return seconds * 1e6


def load_interarrivals_us(path: Path) -> list[float]:
    interarrivals: list[float] = []
    with path.open("r", encoding="utf-8", errors="replace") as handle:
        for line in handle:
            delta_us = parse_ttt_delta_to_us(line)
            if delta_us is not None:
                interarrivals.append(delta_us)
    return interarrivals


def cumulative_times_us(interarrivals_us: list[float]) -> list[float]:
    total = 0.0
    times: list[float] = []
    for delta_us in interarrivals_us:
        total += delta_us
        times.append(total)
    return times


def build_count_bins(event_times_us: list[float], bin_us: float) -> list[int]:
    if not event_times_us or bin_us <= 0:
        return []
    num_bins = int(event_times_us[-1] // bin_us) + 1
    bins = [0] * num_bins
    for t in event_times_us:
        bins[int(t // bin_us)] += 1
    return bins


def autocorrelation_at_lag(values: list[float], lag: int) -> Optional[float]:
    if lag <= 0 or len(values) <= lag:
        return None
    x = values[:-lag]
    y = values[lag:]
    if len(x) < 2:
        return None

    mean_x = statistics.fmean(x)
    mean_y = statistics.fmean(y)
    numerator = sum((a - mean_x) * (b - mean_y) for a, b in zip(x, y))
    den_x = sum((a - mean_x) ** 2 for a in x)
    den_y = sum((b - mean_y) ** 2 for b in y)
    denom = math.sqrt(den_x * den_y)
    if denom == 0.0:
        return None
    return numerator / denom


def circular_phase_concentration(event_times_us: list[float], period_us: float) -> Optional[float]:
    if not event_times_us or period_us <= 0:
        return None

    omega = 2.0 * math.pi / period_us
    cos_sum = 0.0
    sin_sum = 0.0
    for t in event_times_us:
        theta = omega * t
        cos_sum += math.cos(theta)
        sin_sum += math.sin(theta)

    return math.sqrt(cos_sum * cos_sum + sin_sum * sin_sum) / len(event_times_us)


def detect_period(
    interarrivals_us: list[float],
    period_search_min_ms: float,
    period_search_max_ms: float,
    period_bin_us: float,
    period_min_score: float,
    harmonic_score_ratio: float,
) -> Optional[DetectionResult]:
    if not interarrivals_us:
        return None

    event_times_us = cumulative_times_us(interarrivals_us)
    bins = build_count_bins(event_times_us, period_bin_us)
    if len(bins) < 10:
        return None

    min_lag = max(1, int(round((period_search_min_ms * 1000.0) / period_bin_us)))
    max_lag = int(round((period_search_max_ms * 1000.0) / period_bin_us))
    max_lag = min(max_lag, len(bins) - 2)
    if max_lag <= min_lag:
        return None

    candidates: list[PeriodCandidate] = []
    for lag in range(min_lag, max_lag + 1):
        autocorr = autocorrelation_at_lag(bins, lag)
        if autocorr is None:
            continue

        period_us = lag * period_bin_us
        phase_r = circular_phase_concentration(event_times_us, period_us)
        if phase_r is None:
            continue

        combined = 0.5 * max(0.0, autocorr) + 0.5 * phase_r
        candidates.append(
            PeriodCandidate(
                lag_bins=lag,
                period_us=period_us,
                period_ms=period_us / 1000.0,
                autocorr=autocorr,
                phase_r=phase_r,
                combined=combined,
            )
        )

    if not candidates:
        return None

    candidates.sort(key=lambda item: item.combined, reverse=True)
    best = candidates[0]
    by_lag = {item.lag_bins: item for item in candidates}

    chosen = best
    chosen_reason = "best_score"
    for lag in range(1, best.lag_bins):
        if best.lag_bins % lag != 0:
            continue
        candidate = by_lag.get(lag)
        if candidate is None:
            continue
        if candidate.combined >= best.combined * harmonic_score_ratio:
            chosen = candidate
            chosen_reason = f"harmonic_divisor_of_{best.period_ms:.6f}ms"
            break

    return DetectionResult(
        is_reliable=chosen.combined >= period_min_score,
        chosen_reason=chosen_reason,
        best=best,
        chosen=chosen,
        second=candidates[1] if len(candidates) > 1 else None,
        period_min_score=period_min_score,
        harmonic_score_ratio=harmonic_score_ratio,
        period_bin_us=period_bin_us,
        num_events=len(interarrivals_us),
        num_scored_candidates=len(candidates),
    )


def _result_to_json_payload(result: DetectionResult) -> dict:
    return {
        "is_reliable": result.is_reliable,
        "chosen_reason": result.chosen_reason,
        "best": asdict(result.best),
        "chosen": asdict(result.chosen),
        "second": asdict(result.second) if result.second is not None else None,
        "period_min_score": result.period_min_score,
        "harmonic_score_ratio": result.harmonic_score_ratio,
        "period_bin_us": result.period_bin_us,
        "num_events": result.num_events,
        "num_scored_candidates": result.num_scored_candidates,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", required=True, type=Path, help="tcpdump -ttt log path")
    parser.add_argument("--output-json", type=Path, default=None, help="optional JSON output path")
    parser.add_argument("--period-search-min-ms", type=float, default=0.5)
    parser.add_argument("--period-search-max-ms", type=float, default=3.0)
    parser.add_argument("--period-bin-us", type=float, default=50.0)
    parser.add_argument("--period-min-score", type=float, default=0.03)
    parser.add_argument("--harmonic-score-ratio", type=float, default=0.9)
    args = parser.parse_args()

    interarrivals_us = load_interarrivals_us(args.input)
    result = detect_period(
        interarrivals_us=interarrivals_us,
        period_search_min_ms=args.period_search_min_ms,
        period_search_max_ms=args.period_search_max_ms,
        period_bin_us=args.period_bin_us,
        period_min_score=args.period_min_score,
        harmonic_score_ratio=args.harmonic_score_ratio,
    )
    if result is None:
        payload = {"is_reliable": False, "reason": "no_detection", "num_events": len(interarrivals_us)}
    else:
        payload = _result_to_json_payload(result)

    rendered = json.dumps(payload, indent=2)
    print(rendered)

    if args.output_json is not None:
        args.output_json.parent.mkdir(parents=True, exist_ok=True)
        args.output_json.write_text(rendered + "\n", encoding="utf-8")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
