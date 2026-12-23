"""Tests for the ``alloconda generate-ci`` CLI command."""

from __future__ import annotations

import importlib
import importlib.util
import shutil
import subprocess
from pathlib import Path

import pytest
from click.testing import CliRunner

from alloconda.cli import main
from alloconda.cli_ci import generate_ci


def write_project(root: Path, config: str = "", name: str = "demo") -> None:
    root.mkdir(parents=True, exist_ok=True)
    (root / "pyproject.toml").write_text(
        f'[project]\nname = "{name}"\nversion = "1.0.0"\n'
        + ("[tool.alloconda]\n" + config if config else "")
    )


def assert_valid_yaml(path: Path) -> None:
    actionlint = shutil.which("actionlint")
    if actionlint is not None:
        result = subprocess.run(
            [actionlint, str(path)],
            capture_output=True,
            text=True,
            check=False,
        )
        assert result.returncode == 0, result.stdout + result.stderr
        return

    yq = shutil.which("yq")
    if yq is not None:
        result = subprocess.run(
            [yq, ".", str(path)],
            capture_output=True,
            text=True,
            check=False,
        )
        assert result.returncode == 0, result.stderr
        return

    if importlib.util.find_spec("yaml") is not None:
        yaml = importlib.import_module("yaml")
        data = yaml.safe_load(path.read_text())
        assert isinstance(data, dict)
        assert "jobs" in data
        return

    text = path.read_text()
    assert "\t" not in text
    lines = text.splitlines()
    assert any(line.startswith("name: ") for line in lines)
    assert any(line.startswith("on:") for line in lines)
    assert any(line.startswith("jobs:") for line in lines)
    for line in lines:
        if line.strip() and not line.lstrip().startswith("#"):
            assert not line.lstrip().startswith("---")


def test_generate_ci_writes_default_workflow(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = tmp_path / "demo-project"
    write_project(root, name="demo")
    monkeypatch.chdir(tmp_path)

    result = CliRunner().invoke(main, ["generate-ci", "--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    workflow = root / ".github" / "workflows" / "publish.yml"
    assert workflow.is_file()
    text = workflow.read_text()
    assert text.startswith("name: Publish\n")
    assert "astral-sh/setup-uv@36300bab3f61b84e19f32b6bd26b7897f3c7e951" in text
    assert (
        "baskingspot/gh-actions/actions/setup-zig@"
        "6e5a35ac8a17242822bdd04249e548485ed0a839" in text
    )
    assert "version: 0.17.1" in text
    assert (
        "run: uvx --python 3.15 alloconda wheel-all --python-version 3.15 "
        "--include-musllinux" in text
    )
    assert "run: uvx --python 3.15 alloconda sdist" in text
    assert "run: uvx twine check --strict dist/*" in text
    assert "name: dist" in text
    assert "path: dist/" in text
    assert "pypa/gh-action-pypi-publish@" in text
    assert "packages-dir: dist/" in text
    assert "id-token: write" in text
    assert "environment:" in text
    assert "name: pypi" in text
    assert "url: https://pypi.org/p/demo" in text
    assert "Configure a PyPI trusted publisher" in result.output
    assert "to build and publish" in result.output
    assert "Refusing" not in result.output
    assert_valid_yaml(workflow)


def test_generate_ci_respects_project_config(
    tmp_path: Path,
) -> None:
    root = tmp_path / "project"
    write_project(
        root,
        config=(
            'python-version = ["3.14", "3.15"]\n'
            'out-dir = "build/dist"\n'
            'targets = ["manylinux_2_28_x86_64"]\n'
        ),
        name="My.Demo",
    )

    result = CliRunner().invoke(
        generate_ci,
        ["--project-dir", str(root)],
    )

    assert result.exit_code == 0, result.output
    workflow = root / ".github" / "workflows" / "publish.yml"
    text = workflow.read_text()
    assert "run: uvx --python 3.15 alloconda wheel-all --include-musllinux" in text
    assert "--python-version 3.15 --include-musllinux" not in text
    assert "run: uvx --python 3.15 alloconda sdist" in text
    assert "run: uvx twine check --strict build/dist/*" in text
    assert "path: build/dist/" in text
    assert "url: https://pypi.org/p/My.Demo" in text
    assert_valid_yaml(workflow)


def test_generate_ci_abi3_config_omits_python_version_flag(
    tmp_path: Path,
) -> None:
    root = tmp_path / "project"
    write_project(root, config="abi3 = true\n")

    result = CliRunner().invoke(generate_ci, ["--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    text = (root / ".github/workflows/publish.yml").read_text()
    assert "run: uvx --python 3.15 alloconda wheel-all --include-musllinux" in text
    assert "--python-version 3.15" not in text


def test_generate_ci_absolute_out_dir_overrides_dist(
    tmp_path: Path,
) -> None:
    root = tmp_path / "project"
    write_project(root, config=f'out-dir = "{tmp_path / "abs-dist"}"\n')

    result = CliRunner().invoke(generate_ci, ["--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    text = (root / ".github/workflows/publish.yml").read_text()
    assert (
        "run: uvx --python 3.15 alloconda wheel-all --python-version 3.15 "
        "--include-musllinux --out-dir dist" in text
    )
    assert "run: uvx --python 3.15 alloconda sdist --out-dir dist" in text
    assert "run: uvx twine check --strict dist/*" in text


def test_generate_ci_custom_name_and_out(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root)
    out = tmp_path / "ci" / "release.yml"

    result = CliRunner().invoke(
        generate_ci,
        [
            "--project-dir",
            str(root),
            "--name",
            "Release",
            "--out",
            str(out),
        ],
    )

    assert result.exit_code == 0, result.output
    assert out.is_file()
    assert out.read_text().startswith("name: Release\n")
    assert not (root / ".github" / "workflows" / "release.yml").exists()
    assert_valid_yaml(out)


def test_generate_ci_name_yml_sets_filename(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root)

    result = CliRunner().invoke(
        generate_ci,
        ["--project-dir", str(root), "--name", "release.yml"],
    )

    assert result.exit_code == 0, result.output
    workflow = root / ".github" / "workflows" / "release.yml"
    assert workflow.is_file()
    assert workflow.read_text().startswith("name: release\n")


def test_generate_ci_out_directory_uses_default_filename(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root)
    out_dir = tmp_path / "workflows"
    out_dir.mkdir()

    result = CliRunner().invoke(
        generate_ci,
        ["--project-dir", str(root), "--out", str(out_dir)],
    )

    assert result.exit_code == 0, result.output
    assert (out_dir / "publish.yml").is_file()


def test_generate_ci_no_publish_omits_publish_job(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root)

    result = CliRunner().invoke(
        generate_ci,
        ["--project-dir", str(root), "--no-publish"],
    )

    assert result.exit_code == 0, result.output
    text = (root / ".github/workflows/publish.yml").read_text()
    assert "publish:" not in text
    assert "pypa/gh-action-pypi-publish" not in text
    assert "id-token: write" not in text
    assert "Build wheels" in text
    assert "Check distributions" in text
    assert "trusted publisher" not in result.output
    assert "environment pypi" not in result.output
    assert "to build and publish" not in result.output
    assert "to build and check distributions" in result.output
    assert_valid_yaml(root / ".github/workflows/publish.yml")


def test_generate_ci_refuses_overwrite_without_force(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root)
    workflow = root / ".github/workflows/publish.yml"
    workflow.parent.mkdir(parents=True)
    workflow.write_text("existing\n")

    result = CliRunner().invoke(generate_ci, ["--project-dir", str(root)])

    assert result.exit_code == 1
    assert "Refusing to overwrite existing workflow file" in result.output
    assert "--force" in result.output
    assert workflow.read_text() == "existing\n"

    result = CliRunner().invoke(
        generate_ci,
        ["--project-dir", str(root), "--force"],
    )
    assert result.exit_code == 0, result.output
    assert workflow.read_text().startswith("name: Publish\n")


def test_generate_ci_missing_project_dir_errors(tmp_path: Path) -> None:
    result = CliRunner().invoke(
        generate_ci,
        ["--project-dir", str(tmp_path / "missing")],
    )
    assert result.exit_code == 1
    assert "Project directory not found" in result.output


def test_generate_ci_works_without_pyproject(tmp_path: Path) -> None:
    root = tmp_path / "my_project"
    root.mkdir()

    result = CliRunner().invoke(generate_ci, ["--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    text = (root / ".github/workflows/publish.yml").read_text()
    assert "https://pypi.org/p/my_project" in text


def test_generate_ci_quotes_unsafe_workflow_name(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root)

    result = CliRunner().invoke(
        generate_ci,
        ["--project-dir", str(root), "--name", "Release: to PyPI"],
    )

    assert result.exit_code == 0, result.output
    workflow = root / ".github/workflows/release-to-pypi.yml"
    assert workflow.is_file()
    text = workflow.read_text()
    assert 'name: "Release: to PyPI"' in text
    assert_valid_yaml(workflow)
