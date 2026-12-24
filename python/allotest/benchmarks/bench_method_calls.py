"""Benchmark Object.callMethod vs interned-name fast method-call helpers.

Run from python/allotest after building the extension:

    uv run --all-packages --all-groups --all-extras python \
        benchmarks/bench_method_calls.py
"""

from __future__ import annotations

import time
from collections.abc import Callable

import allotest


class Target:
    """Mimic per-query Future completion calls."""

    def __init__(self) -> None:
        self.total = 0

    def done(self) -> None:
        pass

    def set_result(self, value: int) -> None:
        self.total += value


def _measure(
    label: str,
    fn: Callable[[], None],
    iterations: int,
    rounds: int = 5,
) -> float:
    samples: list[int] = []
    for _ in range(rounds):
        start = time.perf_counter_ns()
        fn()
        samples.append(time.perf_counter_ns() - start)
    elapsed = min(samples)
    ns_per_call = elapsed / iterations
    print(f"{label:36s} {ns_per_call:8.1f} ns/call")
    return ns_per_call


def main() -> None:
    iterations = 200_000
    target = Target()

    string_noargs = _measure(
        "callMethod(str, .{})",
        lambda: allotest.bench_call_method(target, "done", iterations, False),
        iterations,
    )
    interned_noargs = _measure(
        "callMethodObjNoArgs(InternedName)",
        lambda: allotest.bench_call_method(target, "done", iterations, True),
        iterations,
    )
    string_onearg = _measure(
        "callMethod(str, .{arg})",
        lambda: allotest.bench_call_method_one_arg(
            target, "set_result", 1, iterations, False
        ),
        iterations,
    )
    interned_onearg = _measure(
        "callMethodObjOneArg(InternedName)",
        lambda: allotest.bench_call_method_one_arg(
            target, "set_result", 1, iterations, True
        ),
        iterations,
    )
    print()
    print(f"no-arg speedup: {string_noargs / interned_noargs:.2f}x")
    print(f"one-arg speedup: {string_onearg / interned_onearg:.2f}x")


if __name__ == "__main__":
    main()
