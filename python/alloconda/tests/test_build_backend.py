"""Tests for the PEP 517 build backend."""

from __future__ import annotations

import tarfile
from pathlib import Path

import pytest

from alloconda.build_backend import build_sdist, build_wheel


def write_project(root: Path, config: str = "") -> None:
    root.mkdir()
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.0.0"\n[tool.alloconda]\n' + config
    )


def patch_wheel_builder(monkeypatch: pytest.MonkeyPatch, captured: dict[str, object]):
    def fake_build_wheel_impl(**kwargs: object) -> Path:
        captured.update(kwargs)
        out_dir = kwargs["out_dir"]
        assert isinstance(out_dir, Path)
        out_dir.mkdir(parents=True, exist_ok=True)
        return out_dir / "demo-0.0.0.whl"

    monkeypatch.setattr("alloconda.build_backend.build_wheel_impl", fake_build_wheel_impl)


def test_build_wheel_passes_single_element_list_as_string(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'python-version = ["3.13"]\n')
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    filename = build_wheel(str(tmp_path / "dist"), {"project-dir": str(root)})

    assert filename == "demo-0.0.0.whl"
    assert captured["python_version"] == "3.13"
    assert isinstance(captured["python_version"], str)


def test_build_wheel_passes_string_python_version(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'python-version = "3.13"\n')
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    build_wheel(str(tmp_path / "dist"), {"project-dir": str(root)})

    assert captured["python_version"] == "3.13"


def test_build_wheel_normalizes_config_settings_python_version_list(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    build_wheel(
        str(tmp_path / "dist"),
        {"project-dir": str(root), "python-version": ["3.14"]},
    )

    assert captured["python_version"] == "3.14"


@pytest.mark.parametrize(
    "config_value",
    ['["3.11", "3.12"]', "[3.13]"],
)
def test_build_wheel_rejects_invalid_python_version_list(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path, config_value: str
) -> None:
    root = tmp_path / "project"
    write_project(root, f"python-version = {config_value}\n")
    called = False

    def fake_build_wheel_impl(**_kwargs: object) -> Path:
        nonlocal called
        called = True
        raise AssertionError("build_wheel_impl should not be called")

    monkeypatch.setattr("alloconda.build_backend.build_wheel_impl", fake_build_wheel_impl)

    with pytest.raises(ValueError) as exc_info:
        build_wheel(str(tmp_path / "dist"), {"project-dir": str(root)})

    message = str(exc_info.value)
    assert "python-version" in message
    assert "--python-version" in message
    assert "wheel-all" in message
    assert not called


@pytest.mark.parametrize(
    ("config_value", "expected"),
    [
        ("debug", "debug"),
        ("safe", "safe"),
        ("fast", "fast"),
        ("small", "small"),
        ("Debug", "debug"),
        ("ReleaseSafe", "safe"),
        ("ReleaseFast", "fast"),
        ("ReleaseSmall", "small"),
    ],
)
def test_build_wheel_normalizes_optimize_mode(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    config_value: str,
    expected: str,
) -> None:
    root = tmp_path / "project"
    write_project(root, f'optimize = "{config_value}"\n')
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    build_wheel(str(tmp_path / "dist"), {"project-dir": str(root)})

    assert captured["release"] is True
    assert captured["optimize"] == expected


def test_build_wheel_config_setting_optimize_overrides_config(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'optimize = "ReleaseFast"\n')
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    build_wheel(
        str(tmp_path / "dist"),
        {"project-dir": str(root), "optimize": "small"},
    )

    assert captured["optimize"] == "small"


def test_build_wheel_debug_overrides_optimize(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'optimize = "fast"\n')
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    build_wheel(
        str(tmp_path / "dist"),
        {"project-dir": str(root), "debug": "true"},
    )

    assert captured["release"] is False
    assert captured["optimize"] == "debug"


@pytest.mark.parametrize("config_value", ["Release", "releasefast", "bogus"])
def test_build_wheel_rejects_invalid_optimize_mode(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    config_value: str,
) -> None:
    root = tmp_path / "project"
    write_project(root, f'optimize = "{config_value}"\n')
    called = False

    def fake_build_wheel_impl(**_kwargs: object) -> Path:
        nonlocal called
        called = True
        raise AssertionError("build_wheel_impl should not be called")

    monkeypatch.setattr("alloconda.build_backend.build_wheel_impl", fake_build_wheel_impl)

    with pytest.raises(ValueError) as exc_info:
        build_wheel(str(tmp_path / "dist"), {"project-dir": str(root)})

    message = str(exc_info.value)
    assert "Unsupported optimize mode" in message
    assert "Use one of: debug, safe, fast, small" in message
    assert not called


def test_build_sdist_excludes_direnv_and_envrc(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root, 'python-version = ["3.13"]\n')
    (root / "README.md").write_text("# Demo\n")
    (root / "src" / "demo").mkdir(parents=True)
    (root / "src" / "demo" / "__init__.py").write_text('"""Demo."""\n')

    outside = tmp_path / "outside.txt"
    outside.write_text("outside the tree\n")
    (root / ".envrc").write_text("use flake\n")
    (root / ".direnv").mkdir()
    (root / ".direnv" / "direnv.toml").write_text("[global]\n")
    escape = root / ".direnv" / "escape"
    escape.symlink_to(outside)
    assert escape.is_symlink()
    assert Path(escape.readlink()).is_absolute()
    assert not escape.readlink().is_relative_to(root)

    sdist_dir = tmp_path / "dist"
    sdist_dir.mkdir()

    archive_name = build_sdist(str(sdist_dir), {"project-dir": str(root)})

    with tarfile.open(sdist_dir / archive_name, "r:gz") as tf:
        members = tf.getmembers()
        names = [member.name for member in members]

    prefix = "demo-0.0.0"
    assert f"{prefix}/pyproject.toml" in names
    assert f"{prefix}/README.md" in names
    assert f"{prefix}/src/demo/__init__.py" in names
    assert not any(name.startswith(f"{prefix}/.direnv") for name in names)
    assert f"{prefix}/.envrc" not in names
    assert not any(member.issym() for member in members)
    assert not any("outside" in name for name in names)
