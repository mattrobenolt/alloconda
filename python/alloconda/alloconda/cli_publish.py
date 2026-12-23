"""``alloconda publish`` command."""

from __future__ import annotations

import os
import shutil
import subprocess
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import click

from . import cli_output as out
from .cli_helpers import (
    config_path,
    config_value,
    find_project_dir,
    read_tool_alloconda,
)
from .cli_sdist import sdist
from .cli_wheel_all import wheel_all

TEST_PYPI_URL = "https://test.pypi.org/legacy/"
UPLOAD_TOOL_UV = "uv"
UPLOAD_TOOL_TWINE = "twine"


def _config_bool_default(config: dict[str, Any], key: str, default: bool) -> bool:
    value = config_value(config, key)
    if value is None:
        return default
    return bool(value)


def find_upload_tool(repository: str | None = None) -> str | None:
    """Return the uploader to use, or ``None`` when neither is installed.

    ``uv publish`` is preferred because it supports PyPI trusted publishing
    (OIDC) in GitHub Actions. ``twine upload`` is used when ``uv`` is missing,
    when a custom named repository is requested (``.pypirc``), or when only
    ``TWINE_*`` credentials are present in the environment.
    """
    has_uv = shutil.which("uv") is not None
    has_twine = shutil.which("twine") is not None
    if has_uv and has_twine:
        if repository and repository.lower() not in {"pypi", "testpypi"}:
            return UPLOAD_TOOL_TWINE
        twine_env = any(
            os.environ.get(name)
            for name in (
                "TWINE_USERNAME",
                "TWINE_PASSWORD",
                "TWINE_REPOSITORY",
                "TWINE_REPOSITORY_URL",
            )
        )
        uv_env = any(
            os.environ.get(name)
            for name in (
                "UV_PUBLISH_TOKEN",
                "UV_PUBLISH_USERNAME",
                "UV_PUBLISH_PASSWORD",
                "UV_PUBLISH_URL",
                "UV_PUBLISH_INDEX",
            )
        )
        if twine_env and not uv_env:
            return UPLOAD_TOOL_TWINE
        return UPLOAD_TOOL_UV
    if has_uv:
        return UPLOAD_TOOL_UV
    if has_twine:
        return UPLOAD_TOOL_TWINE
    return None


def find_check_tool() -> list[str] | None:
    """Return the command prefix for running twine check, if available."""
    if shutil.which("twine"):
        return ["twine"]
    if shutil.which("uvx"):
        return ["uvx", "twine"]
    if shutil.which("uv"):
        return ["uv", "tool", "run", "twine"]
    return None


def resolve_project(
    project_dir: Path | None, *, allow_missing: bool = False
) -> tuple[Path, dict[str, Any]]:
    root: Path | None
    if project_dir is not None:
        root = project_dir.expanduser().resolve()
        if not root.is_dir():
            raise click.ClickException(f"Project directory not found: {root}")
        if not (root / "pyproject.toml").is_file():
            if allow_missing:
                return root, {}
            raise click.ClickException(
                f"pyproject.toml not found in project directory: {root}"
            )
    else:
        found = find_project_dir(Path.cwd())
        root = found.resolve() if found is not None else None
        if root is None:
            if allow_missing:
                return Path.cwd().resolve(), {}
            raise click.ClickException(
                "Could not find pyproject.toml; run from a project directory "
                "or pass --project-dir."
            )

    try:
        config = read_tool_alloconda(root)
    except (OSError, ValueError) as exc:
        raise click.ClickException(
            f"Could not read {root / 'pyproject.toml'}: {exc}"
        ) from exc
    return root, config


def resolve_dist_dir(
    out_dir: Path | None,
    project_root: Path,
    config: dict[str, Any],
) -> Path:
    if out_dir is not None:
        return out_dir.expanduser().resolve()
    configured = config_path(config, project_root, "out-dir")
    if configured is not None:
        return configured.expanduser().resolve()
    return (project_root / "dist").resolve()


def collect_distribution_files(
    dist_dir: Path, *, include_sdist: bool = True
) -> list[Path]:
    if not dist_dir.is_dir():
        return []
    wheels = [p for p in dist_dir.glob("*.whl") if p.is_file()]
    sdists = (
        [p for p in dist_dir.glob("*.tar.gz") if p.is_file()] if include_sdist else []
    )
    return sorted([*wheels, *sdists], key=lambda path: path.name)


def _wheel_all_args(
    *,
    project_dir: Path,
    out_dir: Path,
    versions: tuple[str, ...],
    all_versions: bool,
    targets: tuple[str, ...],
    include_musllinux: bool,
    abi3: bool,
    abi3_version: str | None,
) -> list[str]:
    args = [
        "--project-dir",
        str(project_dir),
        "--out-dir",
        str(out_dir),
    ]
    for version in versions:
        args.extend(["--python-version", version])
    if all_versions:
        args.append("--all")
    for target in targets:
        args.extend(["--target", target])
    if include_musllinux:
        args.append("--include-musllinux")
    if abi3:
        args.append("--abi3")
    if abi3_version:
        args.extend(["--abi3-version", abi3_version])
    return args


def _invoke_subcommand(command: click.Command, args: list[str], label: str) -> None:
    out.verbose_cmd(["alloconda", label, *args])
    try:
        command.main(
            args,
            prog_name=f"alloconda {label}",
            standalone_mode=False,
        )
    except click.ClickException as exc:
        raise click.ClickException(f"{label} failed: {exc.format_message()}") from exc
    except click.Abort as exc:
        raise click.ClickException(f"{label} aborted") from exc


def build_distributions(
    *,
    project_dir: Path,
    out_dir: Path,
    versions: tuple[str, ...] = (),
    all_versions: bool = False,
    targets: tuple[str, ...] = (),
    include_musllinux: bool = False,
    abi3: bool = False,
    abi3_version: str | None = None,
    build_sdist: bool = True,
) -> None:
    """Build wheels with ``wheel-all`` and optionally an sdist."""
    wheel_args = _wheel_all_args(
        project_dir=project_dir,
        out_dir=out_dir,
        versions=versions,
        all_versions=all_versions,
        targets=targets,
        include_musllinux=include_musllinux,
        abi3=abi3,
        abi3_version=abi3_version,
    )
    _invoke_subcommand(wheel_all, wheel_args, "wheel-all")
    if build_sdist:
        sdist_args = [
            "--project-dir",
            str(project_dir),
            "--out-dir",
            str(out_dir),
        ]
        _invoke_subcommand(sdist, sdist_args, "sdist")


@dataclass(frozen=True)
class UploadSettings:
    tool: str
    repository: str | None = None
    repository_url: str | None = None
    token: str | None = field(default=None, repr=False)
    username: str | None = field(default=None, repr=False)
    password: str | None = field(default=None, repr=False)

    def target_description(self) -> str:
        if self.repository_url:
            return self.repository_url
        if self.repository:
            if self.repository.lower() == "pypi":
                return "PyPI (pypi)"
            if self.repository.lower() == "testpypi":
                return "TestPyPI (testpypi)"
            return self.repository
        return "PyPI (default)"

    def command(self, files: list[Path]) -> list[str]:
        return build_upload_command(
            self.tool,
            files,
            repository=self.repository,
            repository_url=self.repository_url,
        )

    def env(self) -> dict[str, str]:
        return build_upload_env(
            self.tool,
            token=self.token,
            username=self.username,
            password=self.password,
        )


def build_upload_command(
    tool: str,
    files: list[Path],
    *,
    repository: str | None = None,
    repository_url: str | None = None,
) -> list[str]:
    file_args = [str(path) for path in files]
    if tool == UPLOAD_TOOL_UV:
        cmd = ["uv", "publish"]
        if repository_url:
            cmd.extend(["--publish-url", repository_url])
        elif repository and repository.lower() == "testpypi":
            cmd.extend(["--publish-url", TEST_PYPI_URL])
        elif repository and repository.lower() != "pypi":
            cmd.extend(["--index", repository])
        cmd.extend(file_args)
        return cmd

    cmd = ["twine", "upload", "--non-interactive"]
    if repository_url:
        cmd.extend(["--repository-url", repository_url])
    elif repository:
        cmd.extend(["--repository", repository])
    cmd.extend(file_args)
    return cmd


def build_upload_env(
    tool: str,
    *,
    token: str | None = None,
    username: str | None = None,
    password: str | None = None,
) -> dict[str, str]:
    env = dict(os.environ)
    if tool == UPLOAD_TOOL_UV:
        if token:
            env["UV_PUBLISH_TOKEN"] = token
            env.pop("UV_PUBLISH_USERNAME", None)
            env.pop("UV_PUBLISH_PASSWORD", None)
        else:
            if username:
                env["UV_PUBLISH_USERNAME"] = username
                env.pop("UV_PUBLISH_TOKEN", None)
            if password:
                env["UV_PUBLISH_PASSWORD"] = password
                env.pop("UV_PUBLISH_TOKEN", None)
        return env

    if token:
        env["TWINE_USERNAME"] = "__token__"
        env["TWINE_PASSWORD"] = token
    else:
        if username:
            env["TWINE_USERNAME"] = username
        if password:
            env["TWINE_PASSWORD"] = password
    return env


def run_distribution_check(
    check_tool: list[str], files: list[Path], *, cwd: Path
) -> None:
    cmd = [*check_tool, "check", "--strict", *(str(path) for path in files)]
    out.verbose_cmd(cmd)
    try:
        result = subprocess.run(
            cmd,
            cwd=cwd,
            capture_output=True,
            text=True,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise click.ClickException(
            f"Could not run {' '.join(check_tool)}: {exc}"
        ) from exc
    stdout = getattr(result, "stdout", "") or ""
    stderr = getattr(result, "stderr", "") or ""
    if result.returncode != 0:
        detail = (stderr or stdout).strip()
        message = "Distribution check (twine check --strict) failed"
        if detail:
            message += f": {detail}"
        raise click.ClickException(message)
    output = stdout.strip()
    if output:
        out.verbose(output)


def confirm_upload(files: list[Path], target: str, *, yes: bool) -> None:
    if yes:
        return
    names = ", ".join(path.name for path in files)
    try:
        confirmed = click.confirm(
            f"Upload {len(files)} distribution(s) ({names}) to {target}?",
            default=False,
        )
    except click.Abort as exc:
        raise click.ClickException(
            "Refusing to publish without confirmation in non-interactive mode; "
            "pass --yes to continue."
        ) from exc
    if not confirmed:
        raise click.Abort()


@click.command("publish")
@click.option(
    "--repository",
    help="Package index name (e.g. pypi, testpypi, or a configured index)",
)
@click.option(
    "--repository-url",
    help="Package index upload endpoint (overrides --repository)",
)
@click.option(
    "--token",
    help="API token for upload (prefer UV_PUBLISH_TOKEN/TWINE_PASSWORD env vars)",
)
@click.option("--username", help="Upload username (prefer environment variables)")
@click.option("--password", help="Upload password/token (prefer environment variables)")
@click.option(
    "--skip-build",
    is_flag=True,
    help="Upload existing distributions in the output directory",
)
@click.option(
    "--skip-check",
    is_flag=True,
    help="Skip twine check --strict before uploading",
)
@click.option(
    "--yes",
    is_flag=True,
    help="Skip the confirmation prompt (required in non-interactive mode)",
)
@click.option(
    "--project-dir",
    type=click.Path(path_type=Path, file_okay=False),
    help="Project root containing pyproject.toml",
)
@click.option(
    "--out-dir",
    "--dist-dir",
    "out_dir",
    type=click.Path(path_type=Path, file_okay=False),
    help="Directory containing distributions (default: dist/ or [tool.alloconda] out-dir)",
)
@click.option(
    "--sdist/--no-sdist",
    "build_sdist",
    default=None,
    help="Build and upload an sdist in addition to wheels (default: true or "
    "[tool.alloconda] publish-sdist)",
)
@click.option(
    "--python-version",
    "versions",
    multiple=True,
    help="Python version to build (repeatable, e.g. 3.15)",
)
@click.option(
    "--all",
    "all_versions",
    is_flag=True,
    help="Build all available Python versions",
)
@click.option(
    "--target",
    "targets",
    multiple=True,
    help="Platform tag to build (repeatable, e.g. manylinux_2_28_x86_64)",
)
@click.option(
    "--include-musllinux",
    is_flag=True,
    help="Include musllinux targets",
)
@click.option(
    "--abi3",
    is_flag=True,
    help="Build stable-ABI (abi3) wheels using the Python limited API",
)
@click.option(
    "--abi3-version",
    "--abi-version",
    "abi3_version",
    help="Minimum Python version for --abi3 (default: 3.11)",
)
def publish(
    repository: str | None,
    repository_url: str | None,
    token: str | None,
    username: str | None,
    password: str | None,
    skip_build: bool,
    skip_check: bool,
    yes: bool,
    project_dir: Path | None,
    out_dir: Path | None,
    build_sdist: bool | None,
    versions: tuple[str, ...],
    all_versions: bool,
    targets: tuple[str, ...],
    include_musllinux: bool,
    abi3: bool,
    abi3_version: str | None,
) -> None:
    """Build, verify, and upload distributions to PyPI or another index."""
    out.verbose("Starting publish")
    if repository and repository_url:
        raise click.ClickException("Use only one of --repository or --repository-url")
    if token and (username or password):
        raise click.ClickException("Use --token or --username/--password, not both")

    project_root, config = resolve_project(project_dir, allow_missing=skip_build)
    dist_dir = resolve_dist_dir(out_dir, project_root, config)
    if build_sdist is None:
        build_sdist = _config_bool_default(
            config,
            "publish-sdist",
            _config_bool_default(config, "sdist", True),
        )
    out.verbose_detail("project root", project_root)
    out.verbose_detail("dist dir", dist_dir)
    out.verbose_detail("build sdist", build_sdist)

    upload_tool = find_upload_tool(repository)
    if upload_tool is None:
        raise click.ClickException(
            "No upload tool found. Install uv (recommended; provides "
            "`uv publish`) or twine (`pip install twine`), then retry."
        )
    out.verbose_detail("upload tool", upload_tool)

    check_tool: list[str] | None = None
    if not skip_check:
        check_tool = find_check_tool()
        if check_tool is None:
            raise click.ClickException(
                "Could not find twine for distribution checks. Install twine, "
                "install uv (for `uvx twine`), or pass --skip-check."
            )
        out.verbose_detail("check tool", " ".join(check_tool))

    if not skip_build:
        out.step("Building distributions")
        build_distributions(
            project_dir=project_root,
            out_dir=dist_dir,
            versions=versions,
            all_versions=all_versions,
            targets=targets,
            include_musllinux=include_musllinux,
            abi3=abi3,
            abi3_version=abi3_version,
            build_sdist=build_sdist,
        )

    files = collect_distribution_files(dist_dir, include_sdist=build_sdist)
    if not files:
        raise click.ClickException(
            f"No distribution files found in {dist_dir}. Build distributions "
            "first, or pass --skip-build only when matching files exist."
        )

    if not skip_check:
        assert check_tool is not None
        out.step(f"Checking {len(files)} distribution(s) with twine")
        run_distribution_check(check_tool, files, cwd=project_root)
        out.success(f"Checked {len(files)} distribution(s)")

    settings = UploadSettings(
        tool=upload_tool,
        repository=repository,
        repository_url=repository_url,
        token=token,
        username=username,
        password=password,
    )
    target = settings.target_description()
    confirm_upload(files, target, yes=yes)

    cmd = settings.command(files)
    env = settings.env()
    out.step(f"Uploading {len(files)} distribution(s) to {target}")
    out.verbose_cmd(cmd)
    try:
        result = subprocess.run(cmd, cwd=project_root, env=env, check=False)
    except (OSError, subprocess.SubprocessError) as exc:
        raise click.ClickException(f"Could not run {upload_tool}: {exc}") from exc
    if result.returncode != 0:
        raise click.ClickException(f"Upload failed with exit code {result.returncode}")
    out.success(f"Uploaded {len(files)} distribution(s) to {target}")
