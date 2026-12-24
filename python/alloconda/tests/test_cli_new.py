"""Tests for the ``alloconda new`` CLI command."""

from __future__ import annotations

import subprocess
import tomllib
from pathlib import Path

import pytest
from click.testing import CliRunner

from alloconda import cli_init
from alloconda.cli import main
from alloconda.cli_init import new


def patch_scaffold(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    monkeypatch.setattr(cli_init, "resolve_fingerprint", lambda *_args, **_kw: "")
    monkeypatch.setattr(
        cli_init.shutil,
        "which",
        lambda name: "/usr/bin/zig" if name == "zig" else None,
    )


def make_local_alloconda(tmp_path: Path) -> Path:
    local_alloconda = tmp_path / "alloconda"
    local_alloconda.mkdir()
    return local_alloconda


def test_new_creates_directory_files_and_pyproject(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_scaffold(monkeypatch)
    alloconda_path = make_local_alloconda(tmp_path)
    dest = tmp_path / "myproj"

    result = CliRunner().invoke(
        new,
        [str(dest), "--alloconda-path", str(alloconda_path)],
    )

    assert result.exit_code == 0, result.output
    assert (dest / "pyproject.toml").is_file()
    assert (dest / "build.zig").is_file()
    assert (dest / "build.zig.zon").is_file()
    assert (dest / "src" / "root.zig").is_file()
    assert (dest / "python" / "myproj" / "__init__.py").is_file()
    assert (dest / "README.md").is_file()
    assert "Created pyproject.toml" in result.output
    assert "Wrote README.md" in result.output
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["project"]["name"] == "myproj"
    assert data["project"]["readme"] == "README.md"
    assert data["project"]["requires-python"] == ">=3.11"
    assert data["build-system"]["build-backend"] == "alloconda.build_backend"
    assert data["tool"]["alloconda"]["package-dir"] == "python/myproj"


def test_new_accepts_name_override(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_scaffold(monkeypatch)
    alloconda_path = make_local_alloconda(tmp_path)
    dest = tmp_path / "some-dir"

    result = CliRunner().invoke(
        new,
        [
            str(dest),
            "--name",
            "custom_name",
            "--module-name",
            "_custom",
            "--alloconda-path",
            str(alloconda_path),
        ],
    )

    assert result.exit_code == 0, result.output
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["project"]["name"] == "custom_name"
    assert data["tool"]["alloconda"]["package-dir"] == "python/custom_name"
    build_zig = (dest / "build.zig").read_text()
    assert '"_custom"' in build_zig or "_custom" in build_zig


def test_new_registers_on_cli_group(tmp_path: Path) -> None:
    result = CliRunner().invoke(main, ["new", "--help"])
    assert result.exit_code == 0, result.output
    assert "Create a project directory" in result.output


def test_new_refuses_non_empty_existing_directory(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_scaffold(monkeypatch)
    alloconda_path = make_local_alloconda(tmp_path)
    dest = tmp_path / "existing"
    dest.mkdir()
    (dest / "keep.txt").write_text("keep\n")

    result = CliRunner().invoke(
        new,
        [str(dest), "--alloconda-path", str(alloconda_path)],
    )

    assert result.exit_code == 1
    assert "non-empty" in result.output
    assert "--force" in result.output
    assert (dest / "keep.txt").read_text() == "keep\n"
    assert not (dest / "build.zig").exists()


def test_new_empty_existing_directory_is_allowed(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_scaffold(monkeypatch)
    alloconda_path = make_local_alloconda(tmp_path)
    dest = tmp_path / "empty"
    dest.mkdir()

    result = CliRunner().invoke(
        new,
        [str(dest), "--alloconda-path", str(alloconda_path)],
    )

    assert result.exit_code == 0, result.output
    assert (dest / "build.zig").is_file()


def test_new_force_overwrites_existing_files(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_scaffold(monkeypatch)
    alloconda_path = make_local_alloconda(tmp_path)
    dest = tmp_path / "existing"
    dest.mkdir()
    (dest / "build.zig").write_text("old\n")

    result = CliRunner().invoke(
        new,
        [str(dest), "--force", "--alloconda-path", str(alloconda_path)],
    )

    assert result.exit_code == 0, result.output
    assert (dest / "build.zig").read_text() != "old\n"
    assert (dest / "pyproject.toml").is_file()


def test_new_existing_pyproject_is_updated_not_replaced(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_scaffold(monkeypatch)
    alloconda_path = make_local_alloconda(tmp_path)
    dest = tmp_path / "existing"
    dest.mkdir()
    (dest / "pyproject.toml").write_text(
        '[project]\nname = "existing"\nversion = "0.9.0"\n'
        'readme = "README.rst"\n'
        'requires-python = ">=3.9"\n'
    )
    (dest / "README.rst").write_text("Existing docs\n")

    result = CliRunner().invoke(
        new,
        [str(dest), "--force", "--alloconda-path", str(alloconda_path)],
    )

    assert result.exit_code == 0, result.output
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["project"]["name"] == "existing"
    assert data["project"]["version"] == "0.9.0"
    assert data["project"]["readme"] == "README.rst"
    assert data["project"]["requires-python"] == ">=3.9"
    assert data["build-system"]["build-backend"] == "alloconda.build_backend"
    assert data["tool"]["alloconda"]["package-dir"] == "python/existing"
    assert (dest / "README.rst").read_text() == "Existing docs\n"
    assert (dest / "README.md").is_file()


def test_new_defaults_to_current_directory(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_scaffold(monkeypatch)
    alloconda_path = make_local_alloconda(tmp_path)
    dest = tmp_path / "inplace"
    dest.mkdir()
    monkeypatch.chdir(dest)

    result = CliRunner().invoke(
        new,
        ["--alloconda-path", str(alloconda_path)],
    )

    assert result.exit_code == 0, result.output
    assert (dest / "pyproject.toml").is_file()
    assert (dest / "build.zig").is_file()
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["project"]["name"] == "inplace"


ALLOCONDA_URL = "git+https://github.com/mattrobenolt/alloconda?ref=main"


def patch_failing_fetch(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    monkeypatch.setattr(
        cli_init.shutil,
        "which",
        lambda name: "/usr/bin/zig" if name == "zig" else None,
    )

    def fake_run(cmd: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
        if "build" in cmd:
            raise AssertionError(f"unexpected build command: {cmd}")
        if "fetch" in cmd:
            return subprocess.CompletedProcess(
                cmd,
                1,
                stdout="",
                stderr="fatal: network unavailable\n",
            )
        raise AssertionError(f"unexpected command: {cmd}")

    monkeypatch.setattr(cli_init.subprocess, "run", fake_run)


def test_new_cleans_up_created_directory_on_fetch_failure(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_failing_fetch(monkeypatch)
    dest = tmp_path / "myproj"

    result = CliRunner().invoke(
        new,
        [str(dest), "--alloconda-path", ALLOCONDA_URL],
    )

    assert result.exit_code != 0
    assert "zig fetch failed" in result.output
    assert not dest.exists()


def test_new_cleans_up_empty_existing_directory_on_fetch_failure(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_failing_fetch(monkeypatch)
    dest = tmp_path / "myproj"
    dest.mkdir()

    result = CliRunner().invoke(
        new,
        [str(dest), "--alloconda-path", ALLOCONDA_URL],
    )

    assert result.exit_code != 0
    assert "zig fetch failed" in result.output
    assert dest.is_dir()
    assert list(dest.iterdir()) == []


def test_new_force_preserves_existing_files_on_fetch_failure(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_failing_fetch(monkeypatch)
    dest = tmp_path / "existing"
    dest.mkdir()
    (dest / "keep.txt").write_text("keep\n")
    (dest / "build.zig").write_text("original build\n")

    result = CliRunner().invoke(
        new,
        [str(dest), "--force", "--alloconda-path", ALLOCONDA_URL],
    )

    assert result.exit_code != 0
    assert "zig fetch failed" in result.output
    assert (dest / "keep.txt").read_text() == "keep\n"
    assert (dest / "build.zig").read_text() == "original build\n"
    assert not (dest / "build.zig.zon").exists()
    assert not (dest / "src").exists()
    assert not (dest / "python").exists()
    assert not (dest / "pyproject.toml").exists()
    assert not (dest / "README.md").exists()


def test_new_removes_newly_created_parent_directories_on_failure(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    patch_failing_fetch(monkeypatch)
    dest = tmp_path / "nested" / "myproj"

    result = CliRunner().invoke(
        new,
        [str(dest), "--alloconda-path", ALLOCONDA_URL],
    )

    assert result.exit_code != 0
    assert not dest.exists()
    assert not (tmp_path / "nested").exists()


def test_new_default_uses_release_tag_for_released_install(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    monkeypatch.setattr(cli_init, "__version__", "0.1.1")
    monkeypatch.setattr(cli_init, "resolve_fingerprint", lambda *_args, **_kw: "")
    monkeypatch.setattr(
        cli_init.shutil,
        "which",
        lambda name: "/usr/bin/zig" if name == "zig" else None,
    )
    commands: list[list[str]] = []

    def fake_run(cmd: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
        commands.append(list(cmd))
        if "fetch" in cmd:
            return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
        raise AssertionError(f"unexpected command: {cmd}")

    monkeypatch.setattr(cli_init.subprocess, "run", fake_run)
    dest = tmp_path / "myproj"

    result = CliRunner().invoke(new, [str(dest)])

    assert result.exit_code == 0, result.output
    assert commands == [
        [
            "zig",
            "fetch",
            "--save=alloconda",
            "git+https://github.com/mattrobenolt/alloconda#v0.1.1",
        ]
    ]
    assert "Pinned alloconda Zig dependency to release tag v0.1.1" in result.output
