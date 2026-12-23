"""Tests for console output helpers, including progress spinners."""

from __future__ import annotations

import io
import threading
import time

import pytest

from alloconda import cli_output as out


class RecordingStream(io.StringIO):
    def __init__(self, *, tty: bool) -> None:
        super().__init__()
        self._tty = tty
        self.flush_count = 0

    def isatty(self) -> bool:
        return self._tty

    def flush(self) -> None:
        self.flush_count += 1
        super().flush()


@pytest.fixture(autouse=True)
def _stable_output(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(out, "_verbose", False)
    monkeypatch.setattr(out, "_quiet", False)
    monkeypatch.setattr(out, "supports_color", lambda: False)
    for name in ("NO_COLOR", "FORCE_COLOR", "CI", "TERM"):
        monkeypatch.delenv(name, raising=False)


def test_spinner_non_tty_prints_status_and_success() -> None:
    stream = RecordingStream(tty=False)
    with out.spinner("Working...", success="Done", stream=stream):
        assert f"{out.ARROW} Working...\n" == stream.getvalue()
        assert stream.flush_count >= 1

    output = stream.getvalue()
    assert f"{out.ARROW} Working..." in output
    assert f"{out.SUCCESS} Done" in output
    assert "\r" not in output
    assert "\x1b" not in output
    assert all(frame not in output for frame in out.SPINNER_FRAMES)


def test_spinner_non_tty_prints_single_status_line_without_completion() -> None:
    stream = RecordingStream(tty=False)
    with out.spinner("Working...", stream=stream):
        pass

    assert stream.getvalue() == f"{out.ARROW} Working...\n"


def test_spinner_non_tty_emits_periodic_heartbeat_without_control_codes() -> None:
    stream = RecordingStream(tty=False)
    with out.spinner("Working...", success="Done", stream=stream, heartbeat=0.01):
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline and stream.getvalue().count("elapsed") < 2:
            time.sleep(0.01)

    output = stream.getvalue()
    assert f"{out.ARROW} Working...\n" in output
    assert output.count("elapsed") >= 2
    assert "Working..." in output
    assert f"{out.SUCCESS} Done" in output
    assert "\r" not in output
    assert "\x1b" not in output
    assert all(frame not in output for frame in out.SPINNER_FRAMES)
    assert all(thread.name != "alloconda-heartbeat" for thread in threading.enumerate())
    assert stream.flush_count >= 2


def test_spinner_non_tty_heartbeat_can_be_disabled() -> None:
    stream = RecordingStream(tty=False)
    with out.spinner("Working...", stream=stream, heartbeat=0):
        time.sleep(0.03)

    assert stream.getvalue() == f"{out.ARROW} Working...\n"


def test_spinner_non_tty_heartbeat_cleans_up_on_exception() -> None:
    stream = RecordingStream(tty=False)
    with (
        pytest.raises(RuntimeError, match="boom"),
        out.spinner("Working...", failure="Failed", stream=stream, heartbeat=0.01),
    ):
        time.sleep(0.03)
        raise RuntimeError("boom")

    output = stream.getvalue()
    assert "elapsed" in output
    assert f"{out.ERROR} Failed" in output
    assert "\r" not in output
    assert "\x1b" not in output
    assert all(thread.name != "alloconda-heartbeat" for thread in threading.enumerate())


@pytest.mark.parametrize("flag", ["_verbose", "_quiet"])
def test_spinner_verbose_or_quiet_disables_animation(
    monkeypatch: pytest.MonkeyPatch, flag: str
) -> None:
    monkeypatch.setattr(out, flag, True)
    stream = RecordingStream(tty=True)
    with out.spinner("Working...", success="Done", stream=stream):
        time.sleep(0.02)

    output = stream.getvalue()
    assert f"{out.ARROW} Working..." in output
    assert f"{out.SUCCESS} Done" in output
    assert "\r" not in output
    assert "\x1b" not in output
    assert all(frame not in output for frame in out.SPINNER_FRAMES)


def test_spinner_ci_disables_animation(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("CI", "true")
    stream = RecordingStream(tty=True)
    with out.spinner("Working...", stream=stream):
        pass

    output = stream.getvalue()
    assert f"{out.ARROW} Working..." in output
    assert "\r" not in output
    assert all(frame not in output for frame in out.SPINNER_FRAMES)


def test_spinner_tty_animates_and_clears_line() -> None:
    stream = RecordingStream(tty=True)
    with out.spinner("Working...", success="Done", stream=stream, interval=0.01):
        deadline = time.monotonic() + 1.0
        while time.monotonic() < deadline and stream.getvalue().count("Working...") < 2:
            time.sleep(0.01)

    output = stream.getvalue()
    assert "Working..." in output
    assert "\r" in output
    assert "\x1b[2K" in output
    assert any(frame in output for frame in out.SPINNER_FRAMES)
    assert output.endswith(f"{out.SUCCESS} Done\n")
    assert all(thread.name != "alloconda-spinner" for thread in threading.enumerate())

    written = len(stream.getvalue())
    time.sleep(0.03)
    assert len(stream.getvalue()) == written


def test_spinner_tty_cleans_up_on_exception() -> None:
    stream = RecordingStream(tty=True)
    with (
        pytest.raises(RuntimeError, match="boom"),
        out.spinner("Working...", failure="Failed", stream=stream, interval=0.01),
    ):
        time.sleep(0.03)
        raise RuntimeError("boom")

    output = stream.getvalue()
    assert "Working..." in output
    assert "\x1b[2K" in output
    assert f"{out.ERROR} Failed" in output
    assert all(thread.name != "alloconda-spinner" for thread in threading.enumerate())


def test_spinner_tty_cleans_up_on_keyboard_interrupt() -> None:
    stream = RecordingStream(tty=True)
    with (
        pytest.raises(KeyboardInterrupt),
        out.spinner("Working...", stream=stream, interval=0.01),
    ):
        time.sleep(0.03)
        raise KeyboardInterrupt()

    output = stream.getvalue()
    assert "Working..." in output
    assert "\x1b[2K" in output
    assert out.SUCCESS not in output
    assert all(thread.name != "alloconda-spinner" for thread in threading.enumerate())


def test_spinner_show_elapsed_appends_duration() -> None:
    stream = RecordingStream(tty=False)
    with out.spinner("Working...", success="Done", show_elapsed=True, stream=stream):
        time.sleep(0.01)

    output = stream.getvalue()
    assert f"{out.SUCCESS} Done (" in output
    assert "s)" in output


def test_spinner_failure_without_message_suppresses_success() -> None:
    stream = RecordingStream(tty=False)
    with (
        pytest.raises(ValueError, match="bad"),
        out.spinner("Working...", success="Done", stream=stream),
    ):
        raise ValueError("bad")

    output = stream.getvalue()
    assert f"{out.ARROW} Working..." in output
    assert f"{out.SUCCESS} Done" not in output
    assert "\r" not in output
