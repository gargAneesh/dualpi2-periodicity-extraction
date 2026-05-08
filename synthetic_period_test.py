#!/usr/bin/env python3
"""Quick synthetic sanity checks for period_finder.detect_period."""

from __future__ import annotations

import argparse
import json
import random
from pathlib import Path

from period_finder import detect_period


def run_case(name: str, interarrivals_us: list[float]) -> dict:
    result = detect_period(
        interarrivals_us=interarrivals_us,
        period_search_min_ms=0.5,
        period_search_max_ms=3.0,
        period_bin_us=50.0,
        period_min_score=0.03,
        harmonic_score_ratio=0.9,
    )
    if result is None:
        return {"case": name, "num_samples": len(interarrivals_us), "detected_period_ms": None, "is_reliable": False}
    return {
        "case": name,
        "num_samples": len(interarrivals_us),
        "detected_period_ms": result.chosen.period_ms,
        "detected_score": result.chosen.combined,
        "is_reliable": result.is_reliable,
        "chosen_reason": result.chosen_reason,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--num-samples", type=int, default=4000)
    parser.add_argument("--output-json", type=Path, default=None)
    args = parser.parse_args()

    rnd = random.Random(args.seed)
    n = max(500, args.num_samples)

    periodic = [1000.0] * n
    jittered = [800.0 + 400.0 * rnd.random() for _ in range(n)]
    random_wide = [10.0 ** rnd.uniform(-0.5, 2.5) * 100.0 for _ in range(n)]

    payload = {
        "seed": args.seed,
        "cases": [
            run_case("constant_1ms", periodic),
            run_case("jittered_0.8_to_1.2ms", jittered),
            run_case("wide_random", random_wide),
        ],
    }

    rendered = json.dumps(payload, indent=2)
    print(rendered)

    if args.output_json is not None:
        args.output_json.parent.mkdir(parents=True, exist_ok=True)
        args.output_json.write_text(rendered + "\n", encoding="utf-8")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
