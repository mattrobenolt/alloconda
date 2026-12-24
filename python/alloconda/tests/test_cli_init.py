"""Tests for ``alloconda init`` and generated build requirements."""

from __future__ import annotations

import contextlib
import io
import os
import re
import shutil
import subprocess
import tomllib
import zlib
from pathlib import Path

import pytest
from click.testing import CliRunner

from alloconda import cli_init
from alloconda import cli_output as out
from alloconda.cli_init import init, new, resolve_alloconda_requirement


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


def _assert_valid_fingerprint(zon: str, package_name: str) -> None:
    match = re.search(r"\.fingerprint = (0x[0-9a-fA-F]+)", zon)
    assert match is not None
    value = int(match.group(1), 16)
    assert value >> 32 == zlib.crc32(package_name.encode("utf-8")) & 0xFFFFFFFF
    assert value & 0xFFFFFFFF not in {0, 0xFFFFFFFF}


def test_resolve_fingerprint_matches_zig_0_17_format(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    (tmp_path / "build.zig.zon").write_text(
        ".{ .name = .demo, .fingerprint = 0x0, .dependencies = .{} }\n"
    )
    monkeypatch.setattr(cli_init.secrets, "randbelow", lambda _upper: 0)

    assert cli_init.resolve_fingerprint(tmp_path) == "0xd642dfa000000001"


def test_init_local_path_resolves_fingerprint_without_zig(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    _patch_zig(monkeypatch, available=True)
    local_alloconda = tmp_path / "alloconda"
    local_alloconda.mkdir()
    dest = tmp_path / "demo"
    dest.mkdir()

    def fail_run(*_args: object, **_kwargs: object) -> None:
        raise AssertionError("scaffolding with a local path must not invoke zig")

    monkeypatch.setattr(cli_init.subprocess, "run", fail_run)

    result = CliRunner().invoke(
        init, ["--dir", str(dest), "--alloconda-path", str(local_alloconda)]
    )

    assert result.exit_code == 0, result.output
    zon = (dest / "build.zig.zon").read_text()
    _assert_valid_fingerprint(zon, "demo")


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
    assert "Wrote README.md" in result.output
    pyproject = dest / "pyproject.toml"
    assert pyproject.is_file()
    data = tomllib.loads(pyproject.read_text())
    assert data["project"]["name"] == "demo"
    assert data["project"]["version"] == "0.1.0"
    assert data["project"]["readme"] == "README.md"
    assert data["project"]["requires-python"] == ">=3.11"
    assert data["build-system"]["requires"] == ["alloconda"]
    assert data["build-system"]["build-backend"] == "alloconda.build_backend"
    assert data["tool"]["alloconda"]["package-dir"] == "python/demo"
    readme = dest / "README.md"
    assert readme.is_file()
    assert readme.read_text().startswith("# demo\n")


def test_init_preserves_existing_pyproject_metadata_and_readme(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    _patch_zig(monkeypatch, available=True)
    _patch_fingerprint(monkeypatch)

    dest = tmp_path / "demo"
    dest.mkdir()
    (dest / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.2.0"\n'
        'description = "Existing project"\n'
        'readme = "docs/INTRO.rst"\n'
        'requires-python = ">=3.9"\n'
    )
    (dest / "docs").mkdir()
    (dest / "docs" / "INTRO.rst").write_text("Existing readme\n")
    local_alloconda = tmp_path / "alloconda"
    local_alloconda.mkdir()

    result = CliRunner().invoke(
        init,
        ["--dir", str(dest), "--alloconda-path", str(local_alloconda)],
    )

    assert result.exit_code == 0, result.output
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["project"]["readme"] == "docs/INTRO.rst"
    assert data["project"]["requires-python"] == ">=3.9"
    assert (dest / "docs" / "INTRO.rst").read_text() == "Existing readme\n"
    assert (dest / "README.md").is_file()


def test_init_adds_readme_metadata_to_existing_pyproject_without_readme(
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
    assert data["project"]["readme"] == "README.md"
    assert data["project"]["description"] == "Existing project"
    assert "requires-python" not in data["project"]
    assert (dest / "README.md").is_file()


def test_init_does_not_overwrite_existing_readme(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    _patch_zig(monkeypatch, available=True)
    _patch_fingerprint(monkeypatch)

    dest = tmp_path / "demo"
    dest.mkdir()
    (dest / "README.md").write_text("# Custom\n")
    local_alloconda = tmp_path / "alloconda"
    local_alloconda.mkdir()

    result = CliRunner().invoke(
        init,
        ["--dir", str(dest), "--force", "--alloconda-path", str(local_alloconda)],
    )

    assert result.exit_code == 0, result.output
    assert (dest / "README.md").read_text() == "# Custom\n"
    assert "Wrote README.md" not in result.output


ALLOCONDA_URL = "git+https://github.com/mattrobenolt/alloconda?ref=main"


def _patch_slow_zig_commands(
    monkeypatch: pytest.MonkeyPatch,
    *,
    fetch_stderr: str = "",
    fetch_stdout: str = "",
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    _patch_zig(monkeypatch, available=True)

    def fake_run(cmd: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
        if "build" in cmd:
            raise AssertionError(f"unexpected build command: {cmd}")
        if "fetch" in cmd:
            return subprocess.CompletedProcess(
                cmd,
                1 if fetch_stderr else 0,
                stdout=fetch_stdout,
                stderr=fetch_stderr,
            )
        raise AssertionError(f"unexpected command: {cmd}")

    monkeypatch.setattr(cli_init.subprocess, "run", fake_run)


def test_init_reports_progress_for_fingerprint_and_fetch(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    _patch_slow_zig_commands(monkeypatch, fetch_stdout="fetched alloconda dependency\n")
    dest = tmp_path / "demo"
    dest.mkdir()

    result = CliRunner().invoke(
        init, ["--dir", str(dest), "--alloconda-path", ALLOCONDA_URL]
    )

    assert result.exit_code == 0, result.output
    output = result.output
    assert "Resolving project fingerprint..." in output
    assert "Resolved project fingerprint" in output
    assert "Fetching alloconda dependency (this may take a moment)..." in output
    assert "Fetched alloconda dependency" in output
    assert "fetched alloconda dependency" in output
    assert output.index("Resolving project fingerprint...") < output.index(
        "Fetching alloconda dependency (this may take a moment)..."
    )
    assert output.index("Resolved project fingerprint") < output.index(
        "Fetching alloconda dependency (this may take a moment)..."
    )
    assert "\r" not in output
    assert "\x1b" not in output
    assert all(frame not in output for frame in out.SPINNER_FRAMES)
    zon = (dest / "build.zig.zon").read_text()
    _assert_valid_fingerprint(zon, "demo")


def test_new_reports_progress_messages(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    _patch_slow_zig_commands(monkeypatch)
    dest = tmp_path / "myproj"

    result = CliRunner().invoke(new, [str(dest), "--alloconda-path", ALLOCONDA_URL])

    assert result.exit_code == 0, result.output
    output = result.output
    assert "Resolving project fingerprint..." in output
    assert "Fetching alloconda dependency (this may take a moment)..." in output
    assert output.index("Resolving project fingerprint...") < output.index(
        "Fetching alloconda dependency (this may take a moment)..."
    )
    assert "\r" not in output
    assert "\x1b" not in output
    assert all(frame not in output for frame in out.SPINNER_FRAMES)


def test_scaffold_project_prints_progress_before_slow_commands(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    _patch_zig(monkeypatch, available=True)
    stream = io.StringIO()
    snapshots: list[str] = []

    def fake_run(cmd: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
        snapshots.append(stream.getvalue())
        if "build" in cmd:
            raise AssertionError(f"unexpected build command: {cmd}")
        if "fetch" in cmd:
            return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
        raise AssertionError(f"unexpected command: {cmd}")

    monkeypatch.setattr(cli_init.subprocess, "run", fake_run)
    with contextlib.redirect_stdout(stream):
        cli_init.scaffold_project(tmp_path / "demo", alloconda_path=ALLOCONDA_URL)

    assert len(snapshots) == 1
    assert "Resolving project fingerprint..." in snapshots[0]
    assert "Resolved project fingerprint" in snapshots[0]
    assert "Fetching alloconda dependency (this may take a moment)..." in snapshots[0]
    assert "Fetched alloconda dependency" not in snapshots[0]
    output = stream.getvalue()
    assert "Fetched alloconda dependency" in output
    _assert_valid_fingerprint((tmp_path / "demo" / "build.zig.zon").read_text(), "demo")
    assert "\r" not in output
    assert "\x1b" not in output


def test_init_fetch_failure_reports_stderr_without_success(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    _patch_slow_zig_commands(monkeypatch, fetch_stderr="fatal: repository not found\n")
    dest = tmp_path / "demo"
    dest.mkdir()

    result = CliRunner().invoke(
        init, ["--dir", str(dest), "--alloconda-path", ALLOCONDA_URL]
    )

    assert result.exit_code != 0
    assert "Fetching alloconda dependency" in result.output
    assert "Fetched alloconda dependency" not in result.output
    assert "zig fetch failed (exit code 1)" in result.output
    assert "fatal: repository not found" in result.output
    assert "\r" not in result.output
    assert "\x1b" not in result.output
    assert dest.is_dir()
    assert list(dest.iterdir()) == []


def test_default_zig_dependency_uses_release_tag_for_index_install(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))

    resolved = cli_init.resolve_default_alloconda_zig_dependency("0.1.1")

    assert resolved.url == "git+https://github.com/mattrobenolt/alloconda#v0.1.1"
    assert resolved.ref == "v0.1.1"
    assert resolved.label == "release tag v0.1.1"
    assert resolved.warning is None


@pytest.mark.parametrize("version", ["unknown", "0.1.1+local", "0.1.1.dev0"])
def test_default_zig_dependency_warns_for_unreleased_version(
    monkeypatch: pytest.MonkeyPatch, version: str
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))

    resolved = cli_init.resolve_default_alloconda_zig_dependency(version)

    assert resolved.url == "git+https://github.com/mattrobenolt/alloconda#main"
    assert resolved.ref == "main"
    assert resolved.warning is not None
    assert "main" in resolved.warning
    assert "--alloconda-path" in resolved.warning


def test_init_defaults_to_release_tag_for_released_install(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    monkeypatch.setattr(cli_init, "__version__", "0.1.1")
    _patch_zig(monkeypatch, available=True)
    _patch_fingerprint(monkeypatch)
    commands: list[list[str]] = []

    def fake_run(cmd: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
        commands.append(list(cmd))
        if "fetch" in cmd:
            return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
        raise AssertionError(f"unexpected command: {cmd}")

    monkeypatch.setattr(cli_init.subprocess, "run", fake_run)
    dest = tmp_path / "demo"
    _write_dest_with_project(dest)

    result = CliRunner().invoke(init, ["--dir", str(dest)])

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
    data = tomllib.loads((dest / "pyproject.toml").read_text())
    assert data["build-system"]["requires"] == ["alloconda"]
    assert "PyPI" not in result.output


def test_init_explicit_url_preserves_requested_ref(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(cli_init, "_read_alloconda_direct_url", lambda: (True, None))
    monkeypatch.setattr(cli_init, "__version__", "0.1.1")
    _patch_zig(monkeypatch, available=True)
    _patch_fingerprint(monkeypatch)
    commands: list[list[str]] = []

    def fake_run(cmd: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
        commands.append(list(cmd))
        if "fetch" in cmd:
            return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
        raise AssertionError(f"unexpected command: {cmd}")

    monkeypatch.setattr(cli_init.subprocess, "run", fake_run)
    dest = tmp_path / "demo"
    _write_dest_with_project(dest)

    result = CliRunner().invoke(
        init, ["--dir", str(dest), "--alloconda-path", ALLOCONDA_URL]
    )

    assert result.exit_code == 0, result.output
    assert commands[0][-1] == ALLOCONDA_URL
    assert "Pinned alloconda Zig dependency" not in result.output


def _make_local_checkout(tmp_path: Path) -> tuple[Path, Path]:
    repo = tmp_path / "repo"
    project = repo / "python" / "alloconda"
    project.mkdir(parents=True)
    (project / "pyproject.toml").write_text(
        '[project]\nname = "alloconda"\nversion = "0.1.1"\n'
    )
    (repo / ".git").mkdir()
    return repo, project


def _patch_local_checkout_direct_url(
    monkeypatch: pytest.MonkeyPatch, project: Path
) -> None:
    monkeypatch.setattr(
        cli_init,
        "_read_alloconda_direct_url",
        lambda: (
            True,
            {"url": project.as_uri(), "dir_info": {"editable": True}},
        ),
    )


def test_default_zig_dependency_pins_release_tag_at_source_head(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    repo, project = _make_local_checkout(tmp_path)

    def fake_git_output(git_root: Path, *args: str) -> str | None:
        assert git_root == repo
        if args == ("rev-parse", "HEAD"):
            return "abcdef1234567890"
        if args == ("remote", "get-url", "origin"):
            return "git@github.com:mattrobenolt/alloconda.git"
        if args == ("tag", "--points-at", "HEAD"):
            return "v0.1.1"
        return None

    monkeypatch.setattr(cli_init, "_git_output", fake_git_output)
    _patch_local_checkout_direct_url(monkeypatch, project)

    resolved = cli_init.resolve_default_alloconda_zig_dependency("0.1.1")

    assert resolved.url == "git+https://github.com/mattrobenolt/alloconda#v0.1.1"
    assert resolved.ref == "v0.1.1"
    assert resolved.label == "release tag v0.1.1"
    assert resolved.warning is None


def test_default_zig_dependency_pins_reachable_source_commit(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    repo, project = _make_local_checkout(tmp_path)

    def fake_git_output(git_root: Path, *args: str) -> str | None:
        assert git_root == repo
        if args == ("rev-parse", "HEAD"):
            return "abcdef1234567890"
        if args == ("remote", "get-url", "origin"):
            return "git@github.com:mattrobenolt/alloconda.git"
        if args == ("tag", "--points-at", "HEAD"):
            return None
        if args[:2] == ("for-each-ref", "--contains"):
            return "refs/remotes/origin/main"
        return None

    monkeypatch.setattr(cli_init, "_git_output", fake_git_output)
    _patch_local_checkout_direct_url(monkeypatch, project)

    resolved = cli_init.resolve_default_alloconda_zig_dependency("0.1.1")

    assert resolved.url == (
        "git+https://github.com/mattrobenolt/alloconda#abcdef1234567890"
    )
    assert resolved.ref == "abcdef1234567890"
    assert resolved.label == "source commit abcdef123456"
    assert resolved.warning is None


def test_default_zig_dependency_warns_and_falls_back_for_unpushed_source(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    repo, project = _make_local_checkout(tmp_path)

    def fake_git_output(git_root: Path, *args: str) -> str | None:
        assert git_root == repo
        if args == ("rev-parse", "HEAD"):
            return "abcdef1234567890"
        if args == ("remote", "get-url", "origin"):
            return "git@github.com:mattrobenolt/alloconda.git"
        return None

    monkeypatch.setattr(cli_init, "_git_output", fake_git_output)
    _patch_local_checkout_direct_url(monkeypatch, project)

    resolved = cli_init.resolve_default_alloconda_zig_dependency("0.1.1")

    assert resolved.url == "git+https://github.com/mattrobenolt/alloconda#main"
    assert resolved.ref == "main"
    assert resolved.label is None
    assert resolved.warning is not None
    assert "not reachable" in resolved.warning
    assert "unpushed" in resolved.warning
    assert "--alloconda-path" in resolved.warning


def test_default_zig_dependency_vcs_direct_url_pins_tag_or_commit(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(
        cli_init,
        "_read_alloconda_direct_url",
        lambda: (
            True,
            {
                "url": "https://github.com/mattrobenolt/alloconda",
                "vcs_info": {
                    "vcs": "git",
                    "requested_revision": "v0.1.1",
                    "commit_id": "0123456789abcdef",
                },
            },
        ),
    )

    resolved = cli_init.resolve_default_alloconda_zig_dependency("0.1.1")

    assert resolved.url == "git+https://github.com/mattrobenolt/alloconda#v0.1.1"
    assert resolved.label == "release tag v0.1.1"

    monkeypatch.setattr(
        cli_init,
        "_read_alloconda_direct_url",
        lambda: (
            True,
            {
                "url": "https://github.com/mattrobenolt/alloconda",
                "vcs_info": {
                    "vcs": "git",
                    "requested_revision": "main",
                    "commit_id": "0123456789abcdef",
                },
            },
        ),
    )

    resolved = cli_init.resolve_default_alloconda_zig_dependency("0.1.1")

    assert resolved.url == (
        "git+https://github.com/mattrobenolt/alloconda#0123456789abcdef"
    )
    assert resolved.label == "source commit 0123456789ab"
    assert resolved.warning is None


def test_default_zig_dependency_vcs_direct_url_without_revision_warns(
    monkeypatch: pytest.MonkeyPatch,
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

    resolved = cli_init.resolve_default_alloconda_zig_dependency("0.1.1")

    assert resolved.url == "git+https://github.com/mattrobenolt/alloconda#main"
    assert resolved.warning is not None
    assert "main" in resolved.warning


def test_default_zig_dependency_source_tree_without_metadata_pins_commit(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    repo, project = _make_local_checkout(tmp_path)

    def fake_git_output(git_root: Path, *args: str) -> str | None:
        assert git_root == repo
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

    resolved = cli_init.resolve_default_alloconda_zig_dependency("unknown")

    assert resolved.url == ("git+https://github.com/mattrobenolt/alloconda#deadbeef")
    assert resolved.ref == "deadbeef"
    assert resolved.warning is None
