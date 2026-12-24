"""Tests for cli_wheel command."""

from __future__ import annotations

import zipfile
from pathlib import Path

import pytest
from click.testing import CliRunner

from alloconda.cli_inspect import inspect_wheel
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


@pytest.mark.parametrize(
    ("optimize_flag", "expected_optimize"),
    [
        ("fast", "fast"),
        ("ReleaseFast", "fast"),
        ("safe", "safe"),
        ("ReleaseSafe", "safe"),
        ("small", "small"),
        ("ReleaseSmall", "small"),
        ("debug", "debug"),
        ("Debug", "debug"),
    ],
)
def test_wheel_passes_normalized_optimize_mode(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    optimize_flag: str,
    expected_optimize: str,
) -> None:
    root = tmp_path / "project"
    write_project(root, "")
    captured: dict[str, str | None] = {"optimize": None}

    def fake_build_wheel(*, optimize: str | None, **_kwargs: object) -> Path:
        captured["optimize"] = optimize
        return root / "demo-0.0.0.whl"

    monkeypatch.setattr("alloconda.cli_wheel.build_wheel", fake_build_wheel)

    runner = CliRunner()
    result = runner.invoke(
        wheel,
        ["--project-dir", str(root), "--optimize", optimize_flag],
    )

    assert result.exit_code == 0, result.output
    assert captured["optimize"] == expected_optimize


def test_wheel_help_promotes_canonical_optimize_modes() -> None:
    result = CliRunner().invoke(wheel, ["--help"])
    assert result.exit_code == 0, result.output
    assert "-Doptimize=fast" in result.output
    assert "-Doptimize=debug" in result.output
    assert "debug, safe, fast, small" in result.output
    assert "ReleaseFast" not in result.output


def test_wheel_record_includes_self_entry(tmp_path: Path) -> None:
    root = tmp_path / "project"
    root.mkdir()
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.0.0"\n'
    )
    package_dir = root / "demo"
    package_dir.mkdir()
    (package_dir / "__init__.py").write_text("")
    lib_path = tmp_path / "libdemo.so"
    lib_path.write_bytes(b"fake library")
    out_dir = tmp_path / "dist"

    result = CliRunner().invoke(
        wheel,
        [
            "--project-dir",
            str(root),
            "--package-dir",
            str(package_dir),
            "--lib",
            str(lib_path),
            "--module",
            "demo",
            "--skip-build",
            "--no-init",
            "--no-fetch",
            "--python-tag",
            "cp315",
            "--abi-tag",
            "cp315",
            "--platform-tag",
            "manylinux_2_28_x86_64",
            "--ext-suffix",
            ".so",
            "--out-dir",
            str(out_dir),
        ],
    )

    assert result.exit_code == 0, result.output
    wheel_path = out_dir / "demo-0.0.0-cp315-cp315-manylinux_2_28_x86_64.whl"
    assert wheel_path.is_file()
    assert inspect_wheel(wheel_path, verify=True)["valid"] is True
    with zipfile.ZipFile(wheel_path) as zf:
        record_name = "demo-0.0.0.dist-info/RECORD"
        record_text = zf.read(record_name).decode()
    assert record_text.count(f"{record_name},,\n") == 1
