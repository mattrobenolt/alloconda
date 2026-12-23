"""Tests for cli_wheel_all module."""

from __future__ import annotations

from pathlib import Path

import click
import pytest
from click.testing import CliRunner

from alloconda.cli_wheel_all import (
    DEFAULT_TARGETS,
    MUSLLINUX_TARGETS,
    parse_target,
    wheel_all,
)


def test_windows_platform_tag_is_rejected() -> None:
    """Windows platform tags are not accepted."""
    with pytest.raises(click.ClickException) as exc_info:
        parse_target("win_amd64")
    assert "Unsupported platform tag" in str(exc_info.value)


def test_include_windows_flag_is_removed() -> None:
    """The --include-windows option no longer exists."""
    runner = CliRunner()
    result = runner.invoke(wheel_all, ["--include-windows"])
    assert result.exit_code == 2
    assert "No such option" in result.output


def test_default_targets_exclude_windows() -> None:
    """Default and musllinux targets do not include Windows."""
    targets = (*DEFAULT_TARGETS, *MUSLLINUX_TARGETS)
    assert all("win" not in target.platform_tag for target in targets)
    assert all("windows" not in (target.pbs_target or "") for target in targets)


def test_wheel_all_uses_resolved_out_dir(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.chdir(tmp_path)
    (tmp_path / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.0.0"\n'
    )
    out_dir = tmp_path / "wheels"
    captured: dict[str, Path | None] = {"out_dir": None}

    def fake_build_wheel(**kwargs: object) -> Path:
        resolved = kwargs["out_dir"]
        assert isinstance(resolved, Path)
        captured["out_dir"] = resolved
        return resolved / "demo-0.0.0.whl"

    monkeypatch.setattr("alloconda.cli_wheel_all.build_wheel", fake_build_wheel)
    monkeypatch.setattr(
        "alloconda.cli_wheel_all.cache_root", lambda _path: tmp_path / "cache"
    )
    monkeypatch.setattr(
        "alloconda.cli_wheel_all.find_cached_entry", lambda *_args: object()
    )

    result = CliRunner().invoke(
        wheel_all,
        [
            "--python-version",
            "3.15",
            "--target",
            "manylinux_2_28_x86_64",
            "--no-fetch",
            "--out-dir",
            str(out_dir),
        ],
    )

    assert result.exit_code == 0, result.output
    assert captured["out_dir"] == out_dir
    assert str(out_dir) in result.output


def test_dry_run_matrix_excludes_windows(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """The dry-run matrix contains macOS and Linux targets only."""
    monkeypatch.chdir(tmp_path)
    (tmp_path / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.0.0"\n'
    )

    runner = CliRunner()
    result = runner.invoke(
        wheel_all,
        [
            "--python-version",
            "3.15",
            "--include-musllinux",
            "--no-fetch",
            "--dry-run",
        ],
    )

    assert result.exit_code == 0, result.output
    assert "macosx_14_0_arm64" in result.output
    assert "musllinux_1_2_x86_64" in result.output
    assert "win_amd64" not in result.output
