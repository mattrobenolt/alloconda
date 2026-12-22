"""``alloconda sdist`` command."""

from __future__ import annotations

import tarfile
from pathlib import Path
from typing import Any

import click

from . import cli_output as out
from .build_backend import build_sdist
from .cli_helpers import (
    config_path,
    find_project_dir,
    read_tool_alloconda,
)


@click.command("sdist")
@click.option(
    "--project-dir",
    type=click.Path(path_type=Path, file_okay=False),
    help="Project root containing pyproject.toml",
)
@click.option(
    "--out-dir",
    type=click.Path(path_type=Path, file_okay=False),
    help="Output directory for sdists (default: dist/)",
)
def sdist(project_dir: Path | None, out_dir: Path | None) -> None:
    """Build a source distribution (.tar.gz) for the current project."""
    out.verbose("Starting sdist build")
    project_root = project_dir or find_project_dir(Path.cwd())
    if project_root is None:
        raise click.ClickException(
            "Could not find pyproject.toml; run from a project directory or "
            "pass --project-dir."
        )
    project_root = _resolve_project_root(project_root)
    out.verbose_detail("project root", project_root)

    config = _read_config(project_root)
    if project_dir is None:
        configured_project_dir = config_path(config, project_root, "project-dir")
        if (
            configured_project_dir is not None
            and configured_project_dir.resolve() != project_root
        ):
            project_root = _resolve_project_root(configured_project_dir)
            out.verbose_detail("configured project root", project_root)
            config = _read_config(project_root)

    resolved_out_dir = (
        out_dir or config_path(config, project_root, "out-dir") or (Path.cwd() / "dist")
    )
    out.verbose_detail("out dir", resolved_out_dir)

    try:
        archive_name = build_sdist(
            str(resolved_out_dir),
            {"project-dir": str(project_root)},
        )
    except (OSError, ValueError, tarfile.TarError) as exc:
        raise click.ClickException(f"Failed to build sdist: {exc}") from exc
    archive_path = resolved_out_dir / archive_name

    out.success(f"Built sdist: {out.path_style(archive_path.name)}")
    if out.is_verbose():
        out.verbose_detail("full path", archive_path)


def _resolve_project_root(path: Path) -> Path:
    root = path.expanduser().resolve()
    if not root.is_dir():
        raise click.ClickException(f"Project directory not found: {root}")
    if not (root / "pyproject.toml").is_file():
        raise click.ClickException(
            f"pyproject.toml not found in project directory: {root}"
        )
    return root


def _read_config(root: Path) -> dict[str, Any]:
    try:
        return read_tool_alloconda(root)
    except (OSError, ValueError) as exc:
        raise click.ClickException(
            f"Could not read {root / 'pyproject.toml'}: {exc}"
        ) from exc
