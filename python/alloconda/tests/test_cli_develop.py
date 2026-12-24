"""Tests for ``alloconda develop`` uv sync compatibility."""

from __future__ import annotations

import sys
import tomllib
from pathlib import Path

import pytest
from click.testing import CliRunner

from alloconda import cli_develop
from alloconda.cli_develop import develop as develop_cmd


def _write_project(root: Path, extra: str = "") -> None:
    root.mkdir(parents=True, exist_ok=True)
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.1.0"\n' + extra
    )


def _patch_uv(monkeypatch: pytest.MonkeyPatch) -> list[list[str]]:
    calls: list[list[str]] = []

    def fake_run(cmd: list[str], **_kwargs: object) -> None:
        calls.append(list(cmd))

    monkeypatch.setattr(cli_develop.subprocess, "run", fake_run)
    monkeypatch.setattr(
        cli_develop, "_resolve_uv_python", lambda _root: "/usr/bin/python"
    )
    return calls


def test_develop_uv_persists_config_settings(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    _write_project(
        root, '\n# keep this comment\n[tool.alloconda]\npackage-dir = "python/demo"\n'
    )
    calls = _patch_uv(monkeypatch)

    result = CliRunner().invoke(develop_cmd, ["--uv", "--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    assert calls == [
        ["uv", "pip", "install", "--python", "/usr/bin/python", "-e", str(root)]
    ]
    text = (root / "pyproject.toml").read_text()
    assert "# keep this comment" in text
    data = tomllib.loads(text)
    packages = data["tool"]["uv"]["config-settings-package"]
    assert packages == {"demo": {"debug": "true"}}


def test_develop_uv_updates_and_cleans_config_settings(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    _write_project(
        root,
        '\n[tool.uv]\nconfig-settings = { custom = "keep" }\n'
        "\n[tool.uv.config-settings-package]\n"
        'demo = { custom = "keep", abi3 = "true", abi3-version = "3.11" }\n'
        'other = { debug = "true" }\n',
    )
    calls = _patch_uv(monkeypatch)

    result = CliRunner().invoke(
        develop_cmd,
        [
            "--uv",
            "--release",
            "--optimize",
            "fast",
            "--abi3",
            "--abi3-version",
            "3.12",
            "--module",
            "custom",
            "--no-init",
            "--project-dir",
            str(root),
        ],
    )

    assert result.exit_code == 0, result.output
    assert "--config-settings" not in calls[0]
    data = tomllib.loads((root / "pyproject.toml").read_text())
    uv = data["tool"]["uv"]
    assert uv["config-settings"] == {"custom": "keep"}
    packages = uv["config-settings-package"]
    assert packages["demo"] == {
        "custom": "keep",
        "release": "true",
        "optimize": "fast",
        "abi3": "true",
        "abi3-version": "3.12",
        "module-name": "custom",
        "no-init": "true",
    }
    assert packages["other"] == {"debug": "true"}

    result = CliRunner().invoke(develop_cmd, ["--uv", "--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    data = tomllib.loads((root / "pyproject.toml").read_text())
    packages = data["tool"]["uv"]["config-settings-package"]
    assert packages["demo"] == {"custom": "keep", "debug": "true"}
    assert packages["other"] == {"debug": "true"}


def test_develop_uv_release_keeps_tool_optimize(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    _write_project(root, '\n[tool.alloconda]\noptimize = "small"\n')
    _patch_uv(monkeypatch)

    result = CliRunner().invoke(
        develop_cmd, ["--uv", "--release", "--project-dir", str(root)]
    )

    assert result.exit_code == 0, result.output
    data = tomllib.loads((root / "pyproject.toml").read_text())
    packages = data["tool"]["uv"]["config-settings-package"]
    assert packages == {"demo": {"release": "true"}}


def test_develop_uv_writes_workspace_root_for_member(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    workspace = tmp_path / "workspace"
    workspace.mkdir()
    (workspace / "pyproject.toml").write_text(
        '[project]\nname = "ws-root"\nversion = "0.0.0"\n'
        '\n[tool.uv.workspace]\nmembers = ["python/*"]\n'
    )
    member = workspace / "python" / "demo"
    _write_project(member)
    _patch_uv(monkeypatch)

    result = CliRunner().invoke(develop_cmd, ["--uv", "--project-dir", str(member)])

    assert result.exit_code == 0, result.output
    workspace_data = tomllib.loads((workspace / "pyproject.toml").read_text())
    assert workspace_data["tool"]["uv"]["config-settings-package"] == {
        "demo": {"debug": "true"}
    }
    member_data = tomllib.loads((member / "pyproject.toml").read_text())
    assert "tool" not in member_data


def test_develop_uv_uses_member_config_when_workspace_excludes_project(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    workspace = tmp_path / "workspace"
    workspace.mkdir()
    root_pyproject = workspace / "pyproject.toml"
    root_pyproject.write_text(
        '[project]\nname = "ws-root"\nversion = "0.0.0"\n'
        '\n[tool.uv.workspace]\nmembers = ["python/*"]\n'
        'exclude = ["python/demo"]\n'
    )
    original_root_pyproject = root_pyproject.read_text()
    member = workspace / "python" / "demo"
    _write_project(member)
    _patch_uv(monkeypatch)

    result = CliRunner().invoke(develop_cmd, ["--uv", "--project-dir", str(member)])

    assert result.exit_code == 0, result.output
    assert root_pyproject.read_text() == original_root_pyproject
    member_data = tomllib.loads((member / "pyproject.toml").read_text())
    assert member_data["tool"]["uv"]["config-settings-package"] == {
        "demo": {"debug": "true"}
    }


def test_develop_pip_keeps_config_settings_on_command(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    _write_project(root)
    original = (root / "pyproject.toml").read_text()
    calls: list[list[str]] = []

    def fake_run(cmd: list[str], **_kwargs: object) -> None:
        calls.append(list(cmd))

    monkeypatch.setattr(cli_develop.subprocess, "run", fake_run)
    monkeypatch.setattr(cli_develop.shutil, "which", lambda _name: None)
    monkeypatch.setattr(
        cli_develop.importlib.util,
        "find_spec",
        lambda name: object() if name == "pip" else None,
    )

    result = CliRunner().invoke(develop_cmd, ["--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    cmd = calls[0]
    assert cmd[:4] == [sys.executable, "-m", "pip", "install"]
    assert "--config-settings" in cmd
    assert "debug=true" in cmd
    assert (root / "pyproject.toml").read_text() == original


def test_develop_uv_falls_back_when_pyproject_has_no_project_name(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    root.mkdir()
    (root / "pyproject.toml").write_text('[project]\nversion = "0.1.0"\n')
    calls = _patch_uv(monkeypatch)

    result = CliRunner().invoke(develop_cmd, ["--uv", "--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    assert "Could not record build settings" in result.output
    assert "--config-settings" in calls[0]
    assert "debug=true" in calls[0]
    data = tomllib.loads((root / "pyproject.toml").read_text())
    assert "tool" not in data


def test_develop_uv_falls_back_when_uv_toml_takes_precedence(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    _write_project(root)
    (root / "uv.toml").write_text("")
    original = (root / "pyproject.toml").read_text()
    calls = _patch_uv(monkeypatch)

    result = CliRunner().invoke(develop_cmd, ["--uv", "--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    assert "uv.toml" in result.output
    assert "Could not record build settings" in result.output
    assert "--config-settings" in calls[0]
    assert "debug=true" in calls[0]
    assert (root / "pyproject.toml").read_text() == original
