"""``alloconda generate-ci`` command."""

from __future__ import annotations

import json
import os
import re
import shlex
import tomllib
from pathlib import Path
from typing import Any
from urllib.parse import quote

import click
from jinja2 import Environment, PackageLoader, StrictUndefined

from . import cli_output as out
from .cli_helpers import find_project_dir

DEFAULT_PYTHON_VERSION = "3.15"
DEFAULT_ZIG_VERSION = "0.17.1"
WORKFLOW_ENV = Environment(
    loader=PackageLoader("alloconda", "templates"),
    autoescape=False,
    keep_trailing_newline=True,
    undefined=StrictUndefined,
)


def _yaml_scalar(value: str) -> str:
    """Return a plain YAML scalar when safe, otherwise a JSON-quoted scalar."""
    if (
        value
        and re.fullmatch(r"[A-Za-z0-9_./@:+-]+", value)
        and value[0] not in "-?:,[]{}#&*!|>'\"%@`"
    ):
        return value
    return json.dumps(value)


def _shell_word(value: str) -> str:
    return shlex.quote(value)


def workflow_filename(name: str) -> str:
    raw = name.strip()
    if raw.lower().endswith((".yml", ".yaml")):
        return raw
    slug = re.sub(r"[^A-Za-z0-9]+", "-", raw).strip("-").lower() or "publish"
    return f"{slug}.yml"


def workflow_display_name(name: str) -> str:
    raw = name.strip()
    if raw.lower().endswith((".yml", ".yaml")):
        stem = raw.rsplit(".", 1)[0].strip()
        return stem or "Publish"
    return raw or "Publish"


def _read_project(
    project_dir: Path | None,
) -> tuple[Path, str, dict[str, Any]]:
    if project_dir is not None:
        root = project_dir.expanduser().resolve()
        if not root.is_dir():
            raise click.ClickException(f"Project directory not found: {root}")
    else:
        found = find_project_dir(Path.cwd())
        root = found.resolve() if found is not None else Path.cwd().resolve()

    project_name = root.name
    config: dict[str, Any] = {}
    pyproject = root / "pyproject.toml"
    if pyproject.is_file():
        try:
            data = tomllib.loads(pyproject.read_text())
        except (OSError, tomllib.TOMLDecodeError) as exc:
            raise click.ClickException(f"Could not read {pyproject}: {exc}") from exc
        project = data.get("project", {})
        if isinstance(project, dict):
            name = project.get("name")
            if isinstance(name, str) and name.strip():
                project_name = name.strip()
        tool = data.get("tool", {})
        if isinstance(tool, dict):
            raw_config = tool.get("alloconda", {})
            if isinstance(raw_config, dict):
                config = {
                    str(key).replace("_", "-"): value
                    for key, value in raw_config.items()
                }
    return root, project_name, config


def _abi3_configured(config: dict[str, Any]) -> bool:
    value = config.get("abi3")
    if value is None:
        return False
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        return bool(value.strip())
    return bool(value)


def _resolve_dist_dir(config: dict[str, Any]) -> tuple[str, bool]:
    """Return ``(dist_dir, override)`` for the generated workflow.

    ``override`` is true when the configured ``out-dir`` is absolute and the
    workflow must pass ``--out-dir dist`` explicitly to stay portable.
    """
    value = config.get("out-dir")
    if isinstance(value, str) and value.strip():
        candidate = value.strip()
        if not Path(candidate).is_absolute():
            return candidate.rstrip("/") or ".", False
        return "dist", True
    return "dist", False


def _build_commands(
    config: dict[str, Any],
) -> tuple[str, str, str, str]:
    dist_dir, override_out_dir = _resolve_dist_dir(config)
    has_versions = config.get("python-version") is not None
    abi3 = _abi3_configured(config)

    wheel_parts = [
        "uvx",
        "--python",
        DEFAULT_PYTHON_VERSION,
        "alloconda",
        "wheel-all",
    ]
    if not has_versions and not abi3:
        wheel_parts.extend(["--python-version", DEFAULT_PYTHON_VERSION])
    wheel_parts.append("--include-musllinux")
    sdist_parts = [
        "uvx",
        "--python",
        DEFAULT_PYTHON_VERSION,
        "alloconda",
        "sdist",
    ]
    if override_out_dir:
        wheel_parts.extend(["--out-dir", dist_dir])
        sdist_parts.extend(["--out-dir", dist_dir])

    wheel_build_command = " ".join(wheel_parts)
    sdist_command = " ".join(sdist_parts)
    check_pattern = f"{dist_dir}/*"
    if re.fullmatch(r"[A-Za-z0-9_./@:+-]+", check_pattern):
        check_target = check_pattern
    else:
        check_target = f"{_shell_word(dist_dir)}/*"
    check_command = f"uvx twine check --strict {check_target}"
    artifact_path = f"{dist_dir}/"
    return (
        wheel_build_command,
        sdist_command,
        check_command,
        _yaml_scalar(artifact_path),
    )


def render_workflow(
    *,
    workflow_name: str,
    project_name: str,
    config: dict[str, Any],
    include_publish: bool,
) -> str:
    (
        wheel_build_command,
        sdist_command,
        check_command,
        artifact_path_yaml,
    ) = _build_commands(config)
    return WORKFLOW_ENV.get_template("github-publish.yml.j2").render(
        workflow_name_yaml=_yaml_scalar(workflow_name),
        project_url_name=quote(project_name, safe="-._"),
        wheel_build_command=wheel_build_command,
        sdist_command=sdist_command,
        check_command=check_command,
        artifact_path_yaml=artifact_path_yaml,
        zig_version=DEFAULT_ZIG_VERSION,
        include_publish=include_publish,
    )


@click.command("generate-ci")
@click.option(
    "--name",
    "workflow_name",
    default="Publish",
    show_default=True,
    help="Workflow name (also used to derive the default filename)",
)
@click.option(
    "--out",
    "out_path",
    type=click.Path(path_type=Path),
    help="Output workflow file or directory (default: .github/workflows/<name>.yml)",
)
@click.option(
    "--project-dir",
    type=click.Path(path_type=Path, file_okay=False),
    help="Project root containing pyproject.toml",
)
@click.option(
    "--publish/--no-publish",
    "include_publish",
    default=True,
    show_default=True,
    help="Include the PyPI trusted-publishing job",
)
@click.option("--force", is_flag=True, help="Overwrite an existing workflow file")
def generate_ci(
    workflow_name: str,
    out_path: Path | None,
    project_dir: Path | None,
    include_publish: bool,
    force: bool,
) -> None:
    """Emit a GitHub Actions workflow that builds and publishes distributions."""
    out.verbose("Starting generate-ci")
    project_root, project_name, config = _read_project(project_dir)
    display_name = workflow_display_name(workflow_name)
    filename = workflow_filename(workflow_name)

    if out_path is not None:
        destination = out_path.expanduser()
        if (destination.exists() and destination.is_dir()) or str(out_path).endswith(
            (os.sep, "/")
        ):
            destination = destination / filename
    else:
        destination = project_root / ".github" / "workflows" / filename

    if destination.exists() and not force:
        raise click.ClickException(
            f"Refusing to overwrite existing workflow file: {destination}. "
            "Pass --force to overwrite it."
        )

    content = render_workflow(
        workflow_name=display_name,
        project_name=project_name,
        config=config,
        include_publish=include_publish,
    )
    try:
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(content)
    except OSError as exc:
        raise click.ClickException(
            f"Could not write workflow file {destination}: {exc}"
        ) from exc

    out.success(f"Wrote {out.path_style(destination)}")
    out.dim("\nNext steps:")
    if include_publish:
        out.bullet(
            "Configure a PyPI trusted publisher for workflow "
            f"{out._style(destination.name, 'cyan')} and environment "
            f"{out._style('pypi', 'cyan')}",
            indent=1,
        )
        out.bullet(
            "Push a version tag (for example "
            f"{out._style('v0.1.0', 'cyan')}) to build and publish",
            indent=1,
        )
    else:
        out.bullet(
            "Push a version tag (for example "
            f"{out._style('v0.1.0', 'cyan')}) to build and check distributions",
            indent=1,
        )
