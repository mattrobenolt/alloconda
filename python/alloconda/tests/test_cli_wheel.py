"""Tests for cli_wheel command."""

from __future__ import annotations

from pathlib import Path

from click.testing import CliRunner

from alloconda.cli_wheel import resolve_python_version, wheel


def write_project(root: Path, config: str) -> None:
    root.mkdir()
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.0.0"\n[tool.alloconda]\n' + config
    )


def test_resolve_python_version_single_element_list() -> None:
    config = {"python-version": ["3.13"]}
    assert resolve_python_version(None, config) == "3.13"


def test_wheel_rejects_list_python_version_config(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root, 'python-version = ["3.11", "3.12"]\n')

    runner = CliRunner()
    result = runner.invoke(wheel, ["--project-dir", str(root)])

    assert result.exit_code == 1
    assert "python-version" in result.output
    assert "--python-version" in result.output
    assert "wheel-all" in result.output


def test_wheel_accepts_single_element_list_python_version(
    monkeypatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'python-version = ["3.13"]\n')

    captured: dict[str, str | None] = {"python_version": None}

    def fake_build_wheel(*, python_version: str | None, **_kwargs: object) -> Path:
        captured["python_version"] = python_version
        return root / "demo-0.0.0.whl"

    monkeypatch.setattr("alloconda.cli_wheel.build_wheel", fake_build_wheel)

    runner = CliRunner()
    result = runner.invoke(wheel, ["--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    assert captured["python_version"] == "3.13"


def test_wheel_flag_overrides_list_python_version_config(
    monkeypatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'python-version = ["3.11", "3.12"]\n')

    captured: dict[str, str | None] = {"python_version": None}

    def fake_build_wheel(*, python_version: str | None, **_kwargs: object) -> Path:
        captured["python_version"] = python_version
        return root / "demo-0.0.0.whl"

    monkeypatch.setattr("alloconda.cli_wheel.build_wheel", fake_build_wheel)

    runner = CliRunner()
    result = runner.invoke(
        wheel, ["--project-dir", str(root), "--python-version", "3.13"]
    )

    assert result.exit_code == 0, result.output
    assert captured["python_version"] == "3.13"
