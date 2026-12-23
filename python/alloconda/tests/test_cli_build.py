"""Tests for cli_build command."""

from __future__ import annotations

import os
from pathlib import Path

import pytest
from click.testing import CliRunner

from alloconda.cli_build import build as build_cmd


def test_build_uses_project_root_as_workdir(monkeypatch, tmp_path: Path) -> None:
    root = tmp_path / "project"
    root.mkdir()
    (root / "pyproject.toml").write_text('[project]\nname = "demo"\nversion = "0.0.0"')

    nested = root / "nested"
    nested.mkdir()

    captured: dict[str, Path | None] = {"workdir": None}

    def fake_build_extension(*, workdir: Path | None, **_kwargs: object) -> Path:
        captured["workdir"] = workdir
        return root / "dummy"

    monkeypatch.setattr("alloconda.cli_build.build_extension", fake_build_extension)

    runner = CliRunner()
    cwd = Path.cwd()
    try:
        os.chdir(nested)
        result = runner.invoke(build_cmd, [])
    finally:
        os.chdir(cwd)

    assert result.exit_code == 0, result.output
    assert captured["workdir"] == root


def test_build_uses_explicit_project_dir(monkeypatch, tmp_path: Path) -> None:
    root = tmp_path / "project"
    root.mkdir()
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.0.0"\n'
        '[tool.alloconda]\nbuild-step = "lib"'
    )
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()

    captured: dict[str, object] = {}

    def fake_build_extension(
        *, workdir: Path | None, build_step: str | None, **_kwargs: object
    ) -> Path:
        captured["workdir"] = workdir
        captured["build_step"] = build_step
        return root / "dummy"

    monkeypatch.setattr("alloconda.cli_build.build_extension", fake_build_extension)
    monkeypatch.chdir(elsewhere)

    result = CliRunner().invoke(build_cmd, ["--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    assert captured["workdir"] == root
    assert captured["build_step"] == "lib"


def test_build_explicit_project_dir_requires_pyproject(
    monkeypatch, tmp_path: Path
) -> None:
    empty = tmp_path / "empty"
    empty.mkdir()
    monkeypatch.setattr(
        "alloconda.cli_build.build_extension",
        lambda **_kwargs: pytest.fail("build_extension should not be called"),
    )

    result = CliRunner().invoke(build_cmd, ["--project-dir", str(empty)])

    assert result.exit_code == 1
    assert "pyproject.toml not found in project directory" in result.output


def test_build_uses_configured_build_step(monkeypatch, tmp_path: Path) -> None:
    root = tmp_path / "project"
    root.mkdir()
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.0.0"\n[tool.alloconda]\nbuild-step = "lib"'
    )

    captured: dict[str, str | None] = {"build_step": None}

    def fake_build_extension(*, build_step: str | None, **_kwargs: object) -> Path:
        captured["build_step"] = build_step
        return root / "dummy"

    monkeypatch.setattr("alloconda.cli_build.build_extension", fake_build_extension)

    runner = CliRunner()
    cwd = Path.cwd()
    try:
        os.chdir(root)
        result = runner.invoke(build_cmd, [])
    finally:
        os.chdir(cwd)

    assert result.exit_code == 0, result.output
    assert captured["build_step"] == "lib"


@pytest.mark.parametrize(
    ("extra_args", "expected_optimize"),
    [
        (["--optimize", "fast"], "fast"),
        (["--optimize", "ReleaseFast"], "fast"),
        (["--optimize", "safe"], "safe"),
        (["--optimize", "ReleaseSafe"], "safe"),
        (["--optimize", "small"], "small"),
        (["--optimize", "ReleaseSmall"], "small"),
        (["--optimize", "debug"], "debug"),
        (["--optimize", "Debug"], "debug"),
        (["--debug"], "debug"),
        ([], None),
    ],
)
def test_build_passes_normalized_optimize_mode(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    extra_args: list[str],
    expected_optimize: str | None,
) -> None:
    root = tmp_path / "project"
    root.mkdir()
    (root / "pyproject.toml").write_text('[project]\nname = "demo"\nversion = "0.0.0"')
    captured: dict[str, str | None] = {"optimize": "sentinel"}

    def fake_build_extension(*, optimize: str | None, **_kwargs: object) -> Path:
        captured["optimize"] = optimize
        return root / "dummy"

    monkeypatch.setattr("alloconda.cli_build.build_extension", fake_build_extension)
    monkeypatch.chdir(root)

    result = CliRunner().invoke(build_cmd, extra_args)

    assert result.exit_code == 0, result.output
    assert captured["optimize"] == expected_optimize


def test_build_help_promotes_canonical_optimize_modes() -> None:
    result = CliRunner().invoke(build_cmd, ["--help"])
    assert result.exit_code == 0, result.output
    assert "-Doptimize=fast" in result.output
    assert "-Doptimize=debug" in result.output
    assert "debug, safe, fast, small" in result.output
    assert "ReleaseFast" not in result.output
