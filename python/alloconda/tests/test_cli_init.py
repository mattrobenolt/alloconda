"""Tests for ``alloconda init`` and generated build requirements."""

from __future__ import annotations

import os
import shutil
import subprocess
import tomllib
from pathlib import Path

import pytest
from click.testing import CliRunner

from alloconda import cli_init
from alloconda.cli_init import init, resolve_alloconda_requirement


def _patch_fingerprint(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(cli_init, "resolve_fingerprint", lambda *_args, **_kw: "")


def _patch_zig(monkeypatch: pytest.MonkeyPatch, available: bool) -> None:
    which = "/usr/bin/zig" if available else None
    monkeypatch.setattr(
        cli_init.shutil,
        "which",
        lambda name: which if name == "zig" else None,
    )


def _write_dest_with_project(dest: Path) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    (dest / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.2.0"\n'
        'description = "Existing project"\n'
    )


def test_released_install_uses_plain_requirement(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    _patch_zig(monkeypatch, available=False)
    _patch_fingerprint(monkeypatch)

    dest = tmp_path / "demo"
    _write_dest_with_project(dest)
    local_alloconda = tmp_path / "alloconda"
    local_alloconda.mkdir()

    result = CliRunner().invoke(
        init,
        ["--dir", str(dest), "--alloconda-path", str(local_alloconda)],
    )

    assert result.exit_code == 0, result.output
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["build-system"]["requires"] == ["alloconda[zig]"]
    assert data["build-system"]["build-backend"] == "alloconda.build_backend"
    assert data["project"]["version"] == "0.2.0"
    assert "PyPI" not in result.output
    assert "Pinned alloconda" not in result.output

    zon = (dest / "build.zig.zon").read_text()
    rel_path = os.path.relpath(local_alloconda, dest)
    assert f'.path = "{rel_path}"' in zon
    assert ".url" not in zon


def test_released_install_with_system_zig_omits_extra(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    _patch_zig(monkeypatch, available=True)
    _patch_fingerprint(monkeypatch)

    dest = tmp_path / "demo"
    _write_dest_with_project(dest)
    local_alloconda = tmp_path / "alloconda"
    local_alloconda.mkdir()

    result = CliRunner().invoke(
        init,
        ["--dir", str(dest), "--alloconda-path", str(local_alloconda)],
    )

    assert result.exit_code == 0, result.output
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["build-system"]["requires"] == ["alloconda"]


@pytest.mark.parametrize(
    ("zig_available", "expected"),
    [
        (
            False,
            (
                "alloconda[zig] @ git+https://github.com/mattrobenolt/alloconda@"
                "0123456789abcdef#subdirectory=python/alloconda"
            ),
        ),
        (
            True,
            (
                "alloconda @ git+https://github.com/mattrobenolt/alloconda@"
                "0123456789abcdef#subdirectory=python/alloconda"
            ),
        ),
    ],
)
def test_vcs_direct_url_pins_build_requirement(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    zig_available: bool,
    expected: str,
) -> None:
    monkeypatch.setattr(
        cli_init,
        "_read_alloconda_direct_url",
        lambda: (
            True,
            {
                "url": "https://github.com/mattrobenolt/alloconda",
                "vcs_info": {"vcs": "git", "commit_id": "0123456789abcdef"},
                "subdirectory": "python/alloconda",
            },
        ),
    )
    _patch_zig(monkeypatch, available=zig_available)
    _patch_fingerprint(monkeypatch)

    dest = tmp_path / "demo"
    _write_dest_with_project(dest)
    local_alloconda = tmp_path / "alloconda"
    local_alloconda.mkdir()

    result = CliRunner().invoke(
        init,
        ["--dir", str(dest), "--alloconda-path", str(local_alloconda)],
    )

    assert result.exit_code == 0, result.output
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["build-system"]["requires"] == [expected]
    assert "Pinned alloconda build requirement to source revision 0123456789ab" in (
        result.output
    )


def test_local_git_checkout_pins_to_commit(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    repo = tmp_path / "repo"
    package_project = repo / "python" / "alloconda"
    package_project.mkdir(parents=True)
    (repo / ".git").mkdir()

    def fake_git_output(git_root: Path, *args: str) -> str | None:
        assert git_root == repo
        if args == ("rev-parse", "HEAD"):
            return "abcdef1234567890"
        if args == ("remote", "get-url", "origin"):
            return "git@github.com:mattrobenolt/alloconda.git"
        if args[:2] == ("for-each-ref", "--contains"):
            return "refs/remotes/origin/main"
        return None

    monkeypatch.setattr(cli_init, "_git_output", fake_git_output)
    monkeypatch.setattr(
        cli_init,
        "_read_alloconda_direct_url",
        lambda: (
            True,
            {
                "url": package_project.as_uri(),
                "dir_info": {"editable": True},
            },
        ),
    )

    resolved = resolve_alloconda_requirement(use_zig_extra=True)

    assert resolved.requirement == (
        "alloconda[zig] @ git+https://github.com/mattrobenolt/alloconda@"
        "abcdef1234567890#subdirectory=python/alloconda"
    )
    assert resolved.pinned_revision == "abcdef1234567890"
    assert resolved.warning is None


def test_local_git_checkout_unpushed_commit_warns_and_falls_back(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    repo = tmp_path / "repo"
    package_project = repo / "python" / "alloconda"
    package_project.mkdir(parents=True)
    (repo / ".git").mkdir()

    def fake_git_output(git_root: Path, *args: str) -> str | None:
        assert git_root == repo
        if args == ("rev-parse", "HEAD"):
            return "abcdef1234567890"
        if args == ("remote", "get-url", "origin"):
            return "git@github.com:mattrobenolt/alloconda.git"
        if args[:2] == ("for-each-ref", "--contains"):
            return None
        return None

    monkeypatch.setattr(cli_init, "_git_output", fake_git_output)
    monkeypatch.setattr(
        cli_init,
        "_read_alloconda_direct_url",
        lambda: (
            True,
            {
                "url": package_project.as_uri(),
                "dir_info": {"editable": True},
            },
        ),
    )

    resolved = resolve_alloconda_requirement(use_zig_extra=True)

    assert resolved.requirement == "alloconda[zig]"
    assert resolved.pinned_revision is None
    assert resolved.warning is not None
    assert "not reachable" in resolved.warning
    assert "unpushed" in resolved.warning
    assert "alloconda[zig]" in resolved.warning


def test_real_git_checkout_reachability_controls_pinning(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    if shutil.which("git") is None:
        pytest.skip("git is not available")
    repo = tmp_path / "repo"
    project = repo / "python" / "alloconda"
    project.mkdir(parents=True)
    (project / "pyproject.toml").write_text(
        '[project]\nname = "alloconda"\nversion = "0.0.1"\n'
    )

    def git(*args: str) -> str:
        result = subprocess.run(
            ["git", "-C", str(repo), *args],
            check=True,
            capture_output=True,
            text=True,
        )
        return result.stdout.strip()

    git("init", "-q")
    git("config", "user.name", "Alloconda Test")
    git("config", "user.email", "test@example.com")
    git("config", "commit.gpgsign", "false")
    git("add", ".")
    git("commit", "-q", "-m", "initial")
    git("remote", "add", "origin", "https://github.com/mattrobenolt/alloconda.git")
    git("update-ref", "refs/remotes/origin/main", "HEAD")

    monkeypatch.setattr(
        cli_init,
        "_read_alloconda_direct_url",
        lambda: (
            True,
            {
                "url": project.as_uri(),
                "dir_info": {"editable": True},
            },
        ),
    )

    head = git("rev-parse", "HEAD")
    resolved = resolve_alloconda_requirement(use_zig_extra=True)
    assert resolved.requirement == (
        "alloconda[zig] @ git+https://github.com/mattrobenolt/alloconda@"
        f"{head}#subdirectory=python/alloconda"
    )
    assert resolved.warning is None

    (project / "note.txt").write_text("unpushed")
    git("add", ".")
    git("commit", "-q", "-m", "unpushed")

    resolved = resolve_alloconda_requirement(use_zig_extra=True)
    assert resolved.requirement == "alloconda[zig]"
    assert resolved.pinned_revision is None
    assert resolved.warning is not None
    assert "not reachable" in resolved.warning


@pytest.mark.parametrize("path_kind", ["repo", "project"])
@pytest.mark.parametrize(
    ("zig_available", "expected_name"),
    [(False, "alloconda[zig]"), (True, "alloconda")],
)
def test_local_alloconda_path_uses_local_build_requirement(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    path_kind: str,
    zig_available: bool,
    expected_name: str,
) -> None:
    repo = tmp_path / "repo"
    project = repo / "python" / "alloconda"
    project.mkdir(parents=True)
    (project / "pyproject.toml").write_text(
        '[project]\nname = "alloconda"\nversion = "0.0.1"\n'
    )
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    _patch_zig(monkeypatch, available=zig_available)
    _patch_fingerprint(monkeypatch)

    dest = tmp_path / "demo"
    _write_dest_with_project(dest)
    alloconda_path = repo if path_kind == "repo" else project

    result = CliRunner().invoke(
        init,
        ["--dir", str(dest), "--alloconda-path", str(alloconda_path)],
    )

    assert result.exit_code == 0, result.output
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["build-system"]["requires"] == [
        f"{expected_name} @ {project.resolve().as_uri()}"
    ]
    assert "local alloconda build requirement" in result.output

    zon = (dest / "build.zig.zon").read_text()
    rel_path = os.path.relpath(alloconda_path, dest)
    assert f'.path = "{rel_path}"' in zon


def test_local_source_checkout_without_git_warns(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    source = tmp_path / "alloconda"
    source.mkdir()
    monkeypatch.setattr(
        cli_init,
        "_read_alloconda_direct_url",
        lambda: (
            True,
            {"url": source.as_uri(), "dir_info": {"editable": True}},
        ),
    )
    monkeypatch.setattr(cli_init, "_find_git_root", lambda _path: None)
    _patch_zig(monkeypatch, available=False)
    _patch_fingerprint(monkeypatch)

    dest = tmp_path / "demo"
    _write_dest_with_project(dest)
    local_alloconda = tmp_path / "local_alloconda"
    local_alloconda.mkdir()

    result = CliRunner().invoke(
        init,
        ["--dir", str(dest), "--alloconda-path", str(local_alloconda)],
    )

    assert result.exit_code == 0, result.output
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["build-system"]["requires"] == ["alloconda[zig]"]
    assert "local source checkout" in result.output
    assert "PyPI" in result.output
    assert "behind" in result.output


def test_vcs_direct_url_without_revision_warns(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(
        cli_init,
        "_read_alloconda_direct_url",
        lambda: (
            True,
            {
                "url": "https://github.com/mattrobenolt/alloconda",
                "vcs_info": {"vcs": "git"},
            },
        ),
    )

    resolved = resolve_alloconda_requirement(use_zig_extra=True)

    assert resolved.requirement == "alloconda[zig]"
    assert resolved.warning is not None
    assert "PyPI" in resolved.warning
    assert "behind" in resolved.warning


def test_unknown_direct_url_warns(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(
        cli_init,
        "_read_alloconda_direct_url",
        lambda: (True, {"url": "https://example.com/alloconda.tar.gz"}),
    )

    resolved = resolve_alloconda_requirement(use_zig_extra=False)

    assert resolved.requirement == "alloconda"
    assert resolved.warning is not None
    assert "PyPI" in resolved.warning


def test_source_tree_without_distribution_metadata_pins(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    repo = tmp_path / "repo"
    project = repo / "python" / "alloconda"
    project.mkdir(parents=True)
    (repo / ".git").mkdir()

    def fake_git_output(git_root: Path, *args: str) -> str | None:
        if args == ("rev-parse", "HEAD"):
            return "deadbeef"
        if args == ("remote", "get-url", "origin"):
            return "https://github.com/mattrobenolt/alloconda.git"
        if args[:2] == ("for-each-ref", "--contains"):
            return "refs/remotes/origin/main"
        return None

    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (False, None))
    monkeypatch.setattr(cli_init, "_source_tree_dir", lambda: project)
    monkeypatch.setattr(cli_init, "_git_output", fake_git_output)

    resolved = resolve_alloconda_requirement(use_zig_extra=True)

    assert resolved.requirement == (
        "alloconda[zig] @ git+https://github.com/mattrobenolt/alloconda@"
        "deadbeef#subdirectory=python/alloconda"
    )


@pytest.mark.parametrize(
    ("remote", "expected"),
    [
        (
            "https://github.com/mattrobenolt/alloconda",
            "https://github.com/mattrobenolt/alloconda",
        ),
        (
            "https://github.com/mattrobenolt/alloconda.git",
            "https://github.com/mattrobenolt/alloconda",
        ),
        (
            "git+https://github.com/mattrobenolt/alloconda",
            "https://github.com/mattrobenolt/alloconda",
        ),
        (
            "git@github.com:mattrobenolt/alloconda.git",
            "https://github.com/mattrobenolt/alloconda",
        ),
        (
            "ssh://git@github.com/mattrobenolt/alloconda.git",
            "https://github.com/mattrobenolt/alloconda",
        ),
    ],
)
def test_normalize_git_url(remote: str, expected: str) -> None:
    assert cli_init._normalize_git_url(remote) == expected


@pytest.mark.parametrize(
    "remote",
    [
        "",
        "file:///tmp/alloconda",
        "relative/path",
        "https://github.com",
    ],
)
def test_normalize_git_url_rejects_unusable_remotes(remote: str) -> None:
    assert cli_init._normalize_git_url(remote) is None


def test_init_creates_basic_pyproject_when_missing(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    _patch_zig(monkeypatch, available=True)
    _patch_fingerprint(monkeypatch)

    dest = tmp_path / "demo"
    dest.mkdir()
    local_alloconda = tmp_path / "alloconda"
    local_alloconda.mkdir()

    result = CliRunner().invoke(
        init,
        ["--dir", str(dest), "--alloconda-path", str(local_alloconda)],
    )

    assert result.exit_code == 0, result.output
    assert "Created pyproject.toml" in result.output
    pyproject = dest / "pyproject.toml"
    assert pyproject.is_file()
    data = tomllib.loads(pyproject.read_text())
    assert data["project"]["name"] == "demo"
    assert data["project"]["version"] == "0.1.0"
    assert data["project"]["requires-python"]
    assert data["build-system"]["requires"] == ["alloconda"]
    assert data["build-system"]["build-backend"] == "alloconda.build_backend"
    assert data["tool"]["alloconda"]["package-dir"] == "python/demo"
