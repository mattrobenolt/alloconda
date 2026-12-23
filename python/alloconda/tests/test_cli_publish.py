"""Tests for the ``alloconda publish`` CLI command."""

from __future__ import annotations

import subprocess
from pathlib import Path
from typing import Any

import pytest
from click.testing import CliRunner

from alloconda import cli_publish
from alloconda.cli import main
from alloconda.cli_publish import (
    build_distributions,
    build_upload_command,
    build_upload_env,
    publish,
)

REPO_URL = "https://upload.example.test/legacy/"


@pytest.fixture(autouse=True)
def _clean_publish_env(monkeypatch: pytest.MonkeyPatch) -> None:
    for name in (
        "TWINE_USERNAME",
        "TWINE_PASSWORD",
        "TWINE_REPOSITORY",
        "TWINE_REPOSITORY_URL",
        "TWINE_NON_INTERACTIVE",
        "UV_PUBLISH_TOKEN",
        "UV_PUBLISH_USERNAME",
        "UV_PUBLISH_PASSWORD",
        "UV_PUBLISH_URL",
        "UV_PUBLISH_INDEX",
    ):
        monkeypatch.delenv(name, raising=False)


def write_project(root: Path, config: str = "") -> None:
    root.mkdir(parents=True, exist_ok=True)
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "1.0.0"\n'
        + ("[tool.alloconda]\n" + config if config else "")
    )


def make_dists(dist_dir: Path) -> tuple[Path, Path]:
    dist_dir.mkdir(parents=True, exist_ok=True)
    wheel = dist_dir / "demo-1.0.0-cp315-cp315-manylinux_2_28_x86_64.whl"
    sdist = dist_dir / "demo-1.0.0.tar.gz"
    wheel.write_bytes(b"wheel")
    sdist.write_bytes(b"sdist")
    return wheel, sdist


def set_tools(monkeypatch: pytest.MonkeyPatch, *tools: str) -> None:
    paths = {name: f"/usr/bin/{name}" for name in tools}
    monkeypatch.setattr(cli_publish.shutil, "which", lambda name: paths.get(name))


class Recorder:
    def __init__(self, *, check_returncode: int = 0, upload_returncode: int = 0):
        self.calls: list[dict[str, Any]] = []
        self.check_returncode = check_returncode
        self.upload_returncode = upload_returncode

    def __call__(
        self, cmd: list[str], **kwargs: Any
    ) -> subprocess.CompletedProcess[str]:
        self.calls.append({"cmd": cmd, **kwargs})
        if "check" in cmd:
            return subprocess.CompletedProcess(
                cmd,
                self.check_returncode,
                stdout="",
                stderr="bad metadata" if self.check_returncode else "",
            )
        return subprocess.CompletedProcess(cmd, self.upload_returncode)

    @property
    def commands(self) -> list[list[str]]:
        return [call["cmd"] for call in self.calls]


def test_find_upload_tool_prefers_uv(monkeypatch: pytest.MonkeyPatch) -> None:
    set_tools(monkeypatch, "uv", "twine")
    assert cli_publish.find_upload_tool() == "uv"


def test_find_upload_tool_uses_twine_for_twine_env(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    set_tools(monkeypatch, "uv", "twine")
    monkeypatch.setenv("TWINE_PASSWORD", "secret")
    assert cli_publish.find_upload_tool() == "twine"


def test_find_upload_tool_uses_twine_for_custom_repository(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    set_tools(monkeypatch, "uv", "twine")
    assert cli_publish.find_upload_tool("custom") == "twine"


def test_find_upload_tool_falls_back_to_twine(monkeypatch: pytest.MonkeyPatch) -> None:
    set_tools(monkeypatch, "twine")
    assert cli_publish.find_upload_tool() == "twine"


def test_find_upload_tool_none(monkeypatch: pytest.MonkeyPatch) -> None:
    set_tools(monkeypatch)
    assert cli_publish.find_upload_tool() is None


def test_find_check_tool_variants(monkeypatch: pytest.MonkeyPatch) -> None:
    set_tools(monkeypatch, "twine", "uvx", "uv")
    assert cli_publish.find_check_tool() == ["twine"]

    set_tools(monkeypatch, "uvx", "uv")
    assert cli_publish.find_check_tool() == ["uvx", "twine"]

    set_tools(monkeypatch, "uv")
    assert cli_publish.find_check_tool() == ["uv", "tool", "run", "twine"]

    set_tools(monkeypatch)
    assert cli_publish.find_check_tool() is None


def test_build_upload_command_uv_flags() -> None:
    files = [Path("/tmp/demo.whl"), Path("/tmp/demo.tar.gz")]
    assert build_upload_command("uv", files) == [
        "uv",
        "publish",
        "/tmp/demo.whl",
        "/tmp/demo.tar.gz",
    ]
    assert build_upload_command("uv", files, repository="pypi") == [
        "uv",
        "publish",
        "/tmp/demo.whl",
        "/tmp/demo.tar.gz",
    ]
    assert build_upload_command("uv", files, repository="testpypi") == [
        "uv",
        "publish",
        "--publish-url",
        "https://test.pypi.org/legacy/",
        "/tmp/demo.whl",
        "/tmp/demo.tar.gz",
    ]
    assert build_upload_command("uv", files, repository="private") == [
        "uv",
        "publish",
        "--index",
        "private",
        "/tmp/demo.whl",
        "/tmp/demo.tar.gz",
    ]
    assert build_upload_command("uv", files, repository_url=REPO_URL) == [
        "uv",
        "publish",
        "--publish-url",
        REPO_URL,
        "/tmp/demo.whl",
        "/tmp/demo.tar.gz",
    ]


def test_build_upload_command_twine_flags() -> None:
    files = [Path("/tmp/demo.whl")]
    assert build_upload_command("twine", files, repository="testpypi") == [
        "twine",
        "upload",
        "--non-interactive",
        "--repository",
        "testpypi",
        "/tmp/demo.whl",
    ]
    assert build_upload_command("twine", files, repository_url=REPO_URL) == [
        "twine",
        "upload",
        "--non-interactive",
        "--repository-url",
        REPO_URL,
        "/tmp/demo.whl",
    ]


def test_build_upload_env_credentials(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("UV_PUBLISH_PASSWORD", "existing")

    uv_env = build_upload_env("uv", token="tok")
    assert uv_env["UV_PUBLISH_TOKEN"] == "tok"
    assert "UV_PUBLISH_PASSWORD" not in uv_env
    assert "UV_PUBLISH_USERNAME" not in uv_env

    monkeypatch.setenv("UV_PUBLISH_TOKEN", "existing")
    uv_user_env = build_upload_env("uv", username="user", password="pw")
    assert uv_user_env["UV_PUBLISH_USERNAME"] == "user"
    assert uv_user_env["UV_PUBLISH_PASSWORD"] == "pw"
    assert "UV_PUBLISH_TOKEN" not in uv_user_env

    twine_env = build_upload_env("twine", token="tok")
    assert twine_env["TWINE_USERNAME"] == "__token__"
    assert twine_env["TWINE_PASSWORD"] == "tok"

    twine_user_env = build_upload_env("twine", username="u", password="p")
    assert twine_user_env["TWINE_USERNAME"] == "u"
    assert twine_user_env["TWINE_PASSWORD"] == "p"


def test_publish_no_tools_errors_before_build(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    set_tools(monkeypatch)
    called: list[Any] = []
    monkeypatch.setattr(
        cli_publish, "build_distributions", lambda **kwargs: called.append(kwargs)
    )

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--yes", "--skip-check"],
    )

    assert result.exit_code == 1
    assert "No upload tool found" in result.output
    assert "uv" in result.output
    assert "twine" in result.output
    assert called == []


def test_publish_requires_confirmation_in_non_interactive_mode(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    make_dists(root / "dist")
    set_tools(monkeypatch, "uv", "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--skip-build", "--skip-check"],
    )

    assert result.exit_code == 1
    assert "non-interactive" in result.output
    assert "--yes" in result.output
    assert recorder.calls == []


def test_publish_interactive_confirmation_can_abort(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    dist = root / "dist"
    make_dists(dist)
    set_tools(monkeypatch, "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--skip-build", "--skip-check"],
        input="n\n",
    )

    assert result.exit_code == 1
    assert "Aborted" in result.output
    assert recorder.calls == []


def test_publish_interactive_confirmation_accepts(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    make_dists(root / "dist")
    set_tools(monkeypatch, "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--skip-build", "--skip-check"],
        input="y\n",
    )

    assert result.exit_code == 0, result.output
    assert "Uploaded 2 distribution(s)" in result.output
    assert len(recorder.calls) == 1


def test_publish_checks_with_twine_then_uploads_with_uv(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    wheel, sdist = make_dists(root / "dist")
    set_tools(monkeypatch, "uv", "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--skip-build", "--yes", "--token", "secret"],
    )

    assert result.exit_code == 0, result.output
    assert "Checked 2 distribution(s)" in result.output
    assert "Uploaded 2 distribution(s)" in result.output
    assert "secret" not in result.output
    check_cmd, upload_cmd = recorder.commands
    assert check_cmd == [
        "twine",
        "check",
        "--strict",
        str(wheel),
        str(sdist),
    ]
    assert upload_cmd == ["uv", "publish", str(wheel), str(sdist)]
    assert recorder.calls[0]["cwd"] == root
    assert recorder.calls[1]["cwd"] == root
    upload_env = recorder.calls[1]["env"]
    assert upload_env["UV_PUBLISH_TOKEN"] == "secret"
    assert "secret" not in " ".join(upload_cmd)


def test_publish_uses_uvx_twine_when_twine_missing(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    wheel, sdist = make_dists(root / "dist")
    set_tools(monkeypatch, "uv", "uvx")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--skip-build", "--yes"],
    )

    assert result.exit_code == 0, result.output
    check_cmd, upload_cmd = recorder.commands
    assert check_cmd == [
        "uvx",
        "twine",
        "check",
        "--strict",
        str(wheel),
        str(sdist),
    ]
    assert upload_cmd == ["uv", "publish", str(wheel), str(sdist)]


def test_publish_falls_back_to_twine_upload(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    wheel, sdist = make_dists(root / "dist")
    set_tools(monkeypatch, "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)

    result = CliRunner().invoke(
        publish,
        [
            "--project-dir",
            str(root),
            "--skip-build",
            "--yes",
            "--repository",
            "testpypi",
        ],
    )

    assert result.exit_code == 0, result.output
    check_cmd, upload_cmd = recorder.commands
    assert check_cmd == ["twine", "check", "--strict", str(wheel), str(sdist)]
    assert upload_cmd == [
        "twine",
        "upload",
        "--non-interactive",
        "--repository",
        "testpypi",
        str(wheel),
        str(sdist),
    ]


def test_publish_uses_uv_tool_run_twine_when_only_uv_available(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    wheel, sdist = make_dists(root / "dist")
    set_tools(monkeypatch, "uv")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--yes", "--skip-build"],
    )

    assert result.exit_code == 0, result.output
    check_cmd, upload_cmd = recorder.commands
    assert check_cmd == [
        "uv",
        "tool",
        "run",
        "twine",
        "check",
        "--strict",
        str(wheel),
        str(sdist),
    ]
    assert upload_cmd == ["uv", "publish", str(wheel), str(sdist)]


def test_publish_check_failure_aborts_upload(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    make_dists(root / "dist")
    set_tools(monkeypatch, "uv", "twine")
    recorder = Recorder(check_returncode=1)
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--skip-build", "--yes"],
    )

    assert result.exit_code == 1
    assert "Distribution check" in result.output
    assert "bad metadata" in result.output
    assert len(recorder.calls) == 1


def test_publish_upload_failure_is_clean_error(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    make_dists(root / "dist")
    set_tools(monkeypatch, "uv", "twine")
    recorder = Recorder(upload_returncode=2)
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--skip-build", "--yes", "--skip-check"],
    )

    assert result.exit_code == 1
    assert "Upload failed with exit code 2" in result.output


def test_publish_empty_dist_dir_errors(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    set_tools(monkeypatch, "uv", "twine")

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--skip-build", "--yes", "--skip-check"],
    )

    assert result.exit_code == 1
    assert "No distribution files found" in result.output


def test_publish_rejects_conflicting_credentials(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    set_tools(monkeypatch, "uv", "twine")

    result = CliRunner().invoke(
        publish,
        [
            "--project-dir",
            str(root),
            "--yes",
            "--skip-build",
            "--token",
            "tok",
            "--password",
            "pw",
        ],
    )

    assert result.exit_code == 1
    assert "not both" in result.output


def test_publish_rejects_repository_and_url(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    set_tools(monkeypatch, "uv", "twine")

    result = CliRunner().invoke(
        publish,
        [
            "--project-dir",
            str(root),
            "--yes",
            "--skip-build",
            "--repository",
            "pypi",
            "--repository-url",
            REPO_URL,
        ],
    )

    assert result.exit_code == 1
    assert "only one" in result.output


def test_publish_skips_sdist_and_respects_config(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'out-dir = "build/dist"\npublish-sdist = false\n')
    wheel, _sdist = make_dists(root / "build" / "dist")
    set_tools(monkeypatch, "uv", "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)
    captured: dict[str, Any] = {}

    def fake_build(**kwargs: Any) -> None:
        captured.update(kwargs)

    monkeypatch.setattr(cli_publish, "build_distributions", fake_build)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--yes", "--skip-check"],
    )

    assert result.exit_code == 0, result.output
    assert captured["out_dir"] == (root / "build" / "dist").resolve()
    assert captured["build_sdist"] is False
    assert recorder.commands[0] == ["uv", "publish", str(wheel)]


def test_publish_sdist_flag_overrides_config(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, "publish-sdist = false\n")
    make_dists(root / "dist")
    set_tools(monkeypatch, "uv", "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)
    captured: dict[str, Any] = {}

    def fake_build(**kwargs: Any) -> None:
        captured.update(kwargs)

    monkeypatch.setattr(cli_publish, "build_distributions", fake_build)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--yes", "--skip-check", "--sdist"],
    )

    assert result.exit_code == 0, result.output
    assert captured["build_sdist"] is True


def test_publish_no_sdist_filters_existing_sdists(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    wheel, _sdist = make_dists(root / "dist")
    set_tools(monkeypatch, "uv", "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)

    result = CliRunner().invoke(
        publish,
        [
            "--project-dir",
            str(root),
            "--skip-build",
            "--skip-check",
            "--no-sdist",
            "--yes",
        ],
    )

    assert result.exit_code == 0, result.output
    assert recorder.commands[0] == ["uv", "publish", str(wheel)]


def test_publish_dist_dir_alias_and_verbose_no_secret_leak(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    custom = tmp_path / "artifacts"
    wheel, sdist = make_dists(custom)
    set_tools(monkeypatch, "uv", "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)
    monkeypatch.setenv("TWINE_PASSWORD", "env-super-secret")

    result = CliRunner().invoke(
        main,
        [
            "-v",
            "publish",
            "--project-dir",
            str(root),
            "--dist-dir",
            str(custom),
            "--skip-build",
            "--skip-check",
            "--yes",
            "--token",
            "cli-super-secret",
        ],
    )

    assert result.exit_code == 0, result.output
    assert "env-super-secret" not in result.output
    assert "cli-super-secret" not in result.output
    upload_cmd = recorder.commands[0]
    assert upload_cmd == [
        "twine",
        "upload",
        "--non-interactive",
        str(wheel),
        str(sdist),
    ]
    assert "cli-super-secret" not in " ".join(upload_cmd)
    assert recorder.calls[0]["env"]["TWINE_PASSWORD"] == "cli-super-secret"
    assert "env-super-secret" not in result.output


def test_publish_no_sdist_skips_build(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    make_dists(root / "dist")
    set_tools(monkeypatch, "uv", "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)
    calls: list[list[str]] = []

    def fake_invoke(command: Any, args: list[str], label: str) -> None:
        calls.append([label, *args])

    monkeypatch.setattr(cli_publish, "_invoke_subcommand", fake_invoke)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--yes", "--skip-check", "--no-sdist"],
    )

    assert result.exit_code == 0, result.output
    assert [call[0] for call in calls] == ["wheel-all"]


def test_publish_forwards_wheel_options_to_wheel_all(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    make_dists(root / "dist")
    set_tools(monkeypatch, "uv", "twine")
    recorder = Recorder()
    monkeypatch.setattr(cli_publish.subprocess, "run", recorder)
    calls: list[list[str]] = []

    def fake_invoke(command: Any, args: list[str], label: str) -> None:
        calls.append([label, *args])

    monkeypatch.setattr(cli_publish, "_invoke_subcommand", fake_invoke)

    result = CliRunner().invoke(
        publish,
        [
            "--project-dir",
            str(root),
            "--yes",
            "--skip-check",
            "--python-version",
            "3.14",
            "--python-version",
            "3.15",
            "--include-musllinux",
            "--target",
            "manylinux_2_28_x86_64",
            "--abi3",
            "--abi3-version",
            "3.11",
        ],
    )

    assert result.exit_code == 0, result.output
    wheel_call, sdist_call = calls
    assert wheel_call == [
        "wheel-all",
        "--project-dir",
        str(root.resolve()),
        "--out-dir",
        str((root / "dist").resolve()),
        "--python-version",
        "3.14",
        "--python-version",
        "3.15",
        "--target",
        "manylinux_2_28_x86_64",
        "--include-musllinux",
        "--abi3",
        "--abi3-version",
        "3.11",
    ]
    assert sdist_call == [
        "sdist",
        "--project-dir",
        str(root.resolve()),
        "--out-dir",
        str((root / "dist").resolve()),
    ]


def test_build_distributions_all_versions_and_no_sdist(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    calls: list[list[str]] = []

    def fake_invoke(command: Any, args: list[str], label: str) -> None:
        calls.append([label, *args])

    monkeypatch.setattr(cli_publish, "_invoke_subcommand", fake_invoke)
    build_distributions(
        project_dir=tmp_path,
        out_dir=tmp_path / "dist",
        all_versions=True,
        build_sdist=False,
    )
    assert calls == [
        [
            "wheel-all",
            "--project-dir",
            str(tmp_path),
            "--out-dir",
            str(tmp_path / "dist"),
            "--all",
        ]
    ]


def test_invoke_subcommand_wraps_click_error(tmp_path: Path) -> None:
    import click

    @click.command()
    def broken() -> None:
        raise click.ClickException("Provide --python-version or --all")

    with pytest.raises(click.ClickException) as excinfo:
        cli_publish._invoke_subcommand(broken, [], "wheel-all")
    assert "wheel-all failed" in excinfo.value.format_message()
    assert "Provide --python-version or --all" in excinfo.value.format_message()


def test_publish_build_failure_stops_before_upload(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    set_tools(monkeypatch, "uv", "twine")
    upload_calls: list[Any] = []

    def fail_build(**kwargs: Any) -> None:
        raise cli_publish.click.ClickException(
            "wheel-all failed: Provide --python-version or --all"
        )

    monkeypatch.setattr(cli_publish, "build_distributions", fail_build)
    monkeypatch.setattr(
        cli_publish.subprocess,
        "run",
        lambda *args, **kwargs: upload_calls.append(args) or None,
    )

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--yes", "--skip-check"],
    )

    assert result.exit_code == 1
    assert "wheel-all failed" in result.output
    assert upload_calls == []


def test_publish_subprocess_oserror_is_clean(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    make_dists(root / "dist")
    set_tools(monkeypatch, "uv", "twine")

    def fail_run(*args: Any, **kwargs: Any) -> None:
        raise OSError("exec failed")

    monkeypatch.setattr(cli_publish.subprocess, "run", fail_run)

    result = CliRunner().invoke(
        publish,
        ["--project-dir", str(root), "--skip-build", "--skip-check", "--yes"],
    )

    assert result.exit_code == 1
    assert "Could not run uv" in result.output
