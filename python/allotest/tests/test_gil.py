"""Tests for GIL release and signal checking."""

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

    def test_restore_then_deferred_deinit(self) -> None:
        # restore() consumes the guard; the deferred deinit() must not restore twice.
        allotest.gil_restore_then_deinit()
        assert allotest.add(2, 3) == 5

    def test_negative_duration_rejected(self) -> None:
        with pytest.raises(ValueError, match="non-negative"):
            allotest.gil_sleep_ms(-1)


class TestSignalChecks:
    def test_check_signals_without_pending_signal(self) -> None:
        assert allotest.check_signals() is None

    def test_check_signals_reports_pending_interrupt(self) -> None:
        assert allotest.check_signals_catches_interrupt() is True

    def test_check_signals_propagates_keyboard_interrupt(self) -> None:
        with pytest.raises(KeyboardInterrupt):
            allotest.check_signals_propagates_interrupt()
