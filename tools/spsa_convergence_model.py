#!/usr/bin/env python3
"""Compare SPSA horizons under Manta's Rule 7c schedule (separable quadratic noise model).

Schedule/noise diagnostic model adapted from Rarog. Not an Elo oracle: compares
cumulative learning and flat-noise drift across candidate horizons and gain
ratios before committing an SPSA registration.
"""

from __future__ import annotations

import argparse
import math
import random
import statistics

ALPHA = 0.601
GAMMA = 0.102
GAMES = 30
SIG_PER_ELO = 2.0 * GAMES / 695.0
GRADIENT_NOISE = math.sqrt(GAMES * 0.55)


def gain_for(iterations: int, r_end: float) -> tuple[float, float]:
    damping = iterations / 10.0
    gain = r_end * (damping + iterations) ** ALPHA / iterations ** (2 * GAMMA)
    return damping, gain


def schedule_metrics(iterations: int, r_end: float) -> tuple[float, float]:
    damping, gain = gain_for(iterations, r_end)
    cumulative_learning = 0.0
    flat_variance = 0.0
    for k in range(1, iterations + 1):
        a_t = gain / (k + damping) ** ALPHA
        c_t = k**-GAMMA
        cumulative_learning += a_t
        flat_variance += (a_t / c_t * GRADIENT_NOISE) ** 2
    return cumulative_learning, math.sqrt(flat_variance)


def run_quadratic(
    dimensions: int,
    iterations: int,
    r_end: float,
    loss_per_step: float,
    seed: int,
) -> float:
    rng = random.Random(seed)
    damping, gain = gain_for(iterations, r_end)
    theta = [1.0 if rng.random() < 0.5 else -1.0 for _ in range(dimensions)]
    for k in range(1, iterations + 1):
        a_t = gain / (k + damping) ** ALPHA
        c_t = k**-GAMMA
        delta = [1 if rng.random() < 0.5 else -1 for _ in theta]
        plus = sum((theta[i] + c_t * delta[i]) ** 2 for i in range(dimensions))
        minus = sum((theta[i] - c_t * delta[i]) ** 2 for i in range(dimensions))
        elo_a, elo_b = -loss_per_step * plus, -loss_per_step * minus
        gradient = -SIG_PER_ELO * (elo_a - elo_b) + rng.gauss(0, GRADIENT_NOISE)
        for i in range(dimensions):
            theta[i] -= a_t * gradient / (delta[i] * c_t)
    return math.sqrt(sum(x * x for x in theta) / dimensions)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--dimensions", type=int, default=30)
    parser.add_argument("--replicas", type=int, default=12)
    args = parser.parse_args(argv)
    schedules = [
        ("rule7c-6k", 6000, 0.00155),
        ("calibrated-5k", 5000, 0.00310),
        ("long-10k", 10000, 0.00235),
    ]
    print("schedule                 iterations  r_end    sum(a_t)  flat-noise SD (steps)")
    for name, iterations, r_end in schedules:
        learning, flat_sd = schedule_metrics(iterations, r_end)
        print(f"{name:24} {iterations:10}  {r_end:.5f}  {learning:8.3f}  {flat_sd:8.3f}")

    print(f"\nQuadratic endpoint RMSE in parameter-step units ({args.replicas} deterministic replicas):")
    for curvature in (0.5, 1.5, 4.0):
        print(f"  curvature {curvature:.1f} Elo/full-step")
        for name, iterations, r_end in schedules:
            values = [
                run_quadratic(args.dimensions, iterations, r_end, curvature, 1000 + replica)
                for replica in range(args.replicas)
            ]
            print(f"    {name:22} {statistics.fmean(values):.3f}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
