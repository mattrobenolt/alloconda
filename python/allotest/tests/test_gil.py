"""Tests for GIL release and signal checking."""

import signal
import threading
import time

import pytest

import allotest


class TestGilRelease:
    def test_gil_is_released_during_sleep(self) -> None:
        ready = threading.Event()

        def worker() -> None:
            ready.set()
            time.sleep(0.05)
            allotest.gil_probe_mark()

        thread = threading.Thread(target=worker)
        thread.start()
        ready.wait()
        try:
            assert allotest.gil_release_probe(250) is True
        finally:
            thread.join()

    def test_deinit_restores_gil(self) -> None:
        allotest.gil_sleep_ms(50)
        # Python APIs must be usable immediately after the guard restores the GIL.
        assert allotest.add(2, 3) == 5

    def test_negative_duration_rejected(self) -> None:
        with pytest.raises(ValueError, match="non-negative"):
            allotest.gil_sleep_ms(-1)


class TestSignalChecks:
    def test_check_signals_without_pending_signal(self) -> None:
        assert allotest.check_signals() is None

    def test_check_signals_runs_python_handler(self) -> None:
        seen: list[int] = []
        ready = threading.Event()
        old_handler = signal.signal(signal.SIGINT, lambda signum, _frame: seen.append(signum))

        def sender() -> None:
            ready.set()
            time.sleep(0.05)
            signal.raise_signal(signal.SIGINT)

        thread = threading.Thread(target=sender)
        try:
            thread.start()
            ready.wait()
            allotest.gil_sleep_then_check_signals(250)
            thread.join()
        finally:
            signal.signal(signal.SIGINT, old_handler)
        assert seen == [signal.SIGINT]

    def test_check_signals_raises_keyboard_interrupt(self) -> None:
        ready = threading.Event()

        def sender() -> None:
            ready.set()
            time.sleep(0.05)
            signal.raise_signal(signal.SIGINT)

        thread = threading.Thread(target=sender)
        thread.start()
        ready.wait()
        try:
            with pytest.raises(KeyboardInterrupt):
                allotest.gil_sleep_then_check_signals(250)
        finally:
            thread.join()
