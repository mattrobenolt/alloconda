import fnmatch
import importlib.util
import os
import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path, PurePosixPath
from typing import Any

import click
import tomlkit
from tomlkit.exceptions import TOMLKitError

from . import cli_output as out
from .cli_helpers import (
    CLICK_OPTIMIZE_CHOICES,
    config_bool,
    config_path,
    config_value,
    find_project_dir,
    read_tool_alloconda,
    resolve_abi3_cli_settings,
    resolve_optimize_mode,
    resolve_release_mode,
)

_UV_CONFIG_PACKAGE_KEYS = (
    "release",
    "debug",
    "optimize",
    "module-name",
    "lib",
    "package-dir",
    "ext-suffix",
    "zig-target",
    "python-include",
    "skip-build",
    "no-init",
    "force-init",
    "use-pypi-zig",
    "abi3",
    "abi3-version",
)


@click.command()
@click.option("--release", is_flag=True, help="Build with -Doptimize=fast")
@click.option("--debug", is_flag=True, help="Build with -Doptimize=debug")
@click.option(
    "--optimize",
    type=click.Choice(CLICK_OPTIMIZE_CHOICES),
    metavar="[debug|safe|fast|small]",
    help="Optimize mode: debug, safe, fast, small",
)
@click.option("--module", "module_name", help="Override module name (PyInit_*)")
@click.option(
    "--lib", "lib_path", type=click.Path(path_type=Path), help="Path to built library"
)
@click.option(
    "--package-dir",
    type=click.Path(path_type=Path, file_okay=False),
    help="Python package directory to install the extension",
)
@click.option(
    "--ext-suffix",
    help="Override extension suffix (default from running Python)",
)
@click.option("--zig-target", help="Zig target triple for cross builds")
@click.option("--python-include", help="Python include path for cross builds")
@click.option(
    "--abi3",
    is_flag=True,
    help="Build against the Python limited API (stable ABI)",
)
@click.option(
    "--abi3-version",
    "--abi-version",
    "abi3_version",
    help="Minimum Python version for --abi3 (default: 3.11)",
)
@click.option("--skip-build", is_flag=True, help="Skip zig build step")
@click.option("--no-init", is_flag=True, help="Skip __init__.py generation")
@click.option("--force-init", is_flag=True, help="Overwrite existing __init__.py")
@click.option(
    "--project-dir",
    type=click.Path(path_type=Path, file_okay=False),
    help="Project root containing pyproject.toml",
)
@click.option(
    "--pip-arg",
    "pip_args",
    multiple=True,
    help="Extra argument to pass to pip (repeatable)",
)
@click.option("--uv", "use_uv", is_flag=True, help="Use uv pip for editable install")
@click.option(
    "--use-pypi-zig",
    is_flag=True,
    help="Use ziglang PyPI package instead of system zig",
)
def develop(
    release: bool,
    debug: bool,
    optimize: str | None,
    module_name: str | None,
    lib_path: Path | None,
    package_dir: Path | None,
    ext_suffix: str | None,
    zig_target: str | None,
    python_include: str | None,
    abi3: bool,
    abi3_version: str | None,
    skip_build: bool,
    no_init: bool,
    force_init: bool,
    project_dir: Path | None,
    pip_args: tuple[str, ...],
    use_uv: bool,
    use_pypi_zig: bool,
) -> None:
    """Build and install the project in editable mode."""
    cli_module_name = module_name
    cli_lib_path = lib_path
    cli_package_dir = package_dir
    cli_ext_suffix = ext_suffix
    cli_zig_target = zig_target
    cli_python_include = python_include
    cli_skip_build = skip_build
    cli_no_init = no_init
    cli_force_init = force_init
    cli_use_pypi_zig = use_pypi_zig
    cli_optimize = optimize
    cli_abi3 = abi3
    cli_abi3_version = abi3_version
    project_root = (project_dir or find_project_dir(Path.cwd()) or Path.cwd()).resolve()
    config = read_tool_alloconda(project_root, package_dir)

    module_name = module_name or config_value(config, "module-name")
    lib_path = lib_path or config_path(config, project_root, "lib")
    package_dir = package_dir or config_path(config, project_root, "package-dir")
    ext_suffix = ext_suffix or config_value(config, "ext-suffix")
    zig_target = zig_target or config_value(config, "zig-target")
    python_include = python_include or config_value(config, "python-include")
    build_step = config_value(config, "build-step")
    skip_build = skip_build or config_bool(config, "skip-build")
    no_init = no_init or config_bool(config, "no-init")
    force_init = force_init or config_bool(config, "force-init")
    use_pypi_zig = use_pypi_zig or config_bool(config, "use-pypi-zig")
    abi3, abi3_version = resolve_abi3_cli_settings(
        abi3_flag=abi3,
        abi3_version_flag=abi3_version,
        config=config,
    )
    release_flag = release
    debug_flag = debug
    release = resolve_release_mode(
        release_flag=release_flag,
        debug_flag=debug_flag,
        config=config,
        default_release=False,
    )
    if not release_flag and not debug_flag:
        release = False
    optimize = resolve_optimize_mode(
        release=release,
        optimize_flag=optimize,
        config=config,
    )

    has_uv = shutil.which("uv") is not None
    has_pip = importlib.util.find_spec("pip") is not None

    out.verbose_detail("has uv", has_uv)
    out.verbose_detail("has pip", has_pip)

    if use_uv or (not has_pip and has_uv):
        installer = "uv pip"
        python = _resolve_uv_python(project_root)
        cmd = ["uv", "pip", "install", "--python", python, "-e", str(project_root)]
    elif has_pip:
        installer = "pip"
        cmd = [sys.executable, "-m", "pip", "install", "-e", str(project_root)]
    else:
        raise click.ClickException(
            "pip is not available; install pip or re-run with --uv."
        )

    out.step(f"Installing in editable mode with {installer}")
    if installer == "uv pip":
        uv_settings = _build_uv_config_settings(
            release=release,
            optimize=optimize,
            optimize_cli=cli_optimize is not None,
            module_name=cli_module_name,
            lib_path=cli_lib_path,
            package_dir=cli_package_dir,
            ext_suffix=cli_ext_suffix,
            zig_target=cli_zig_target,
            python_include=cli_python_include,
            skip_build=cli_skip_build,
            no_init=cli_no_init,
            force_init=cli_force_init,
            use_pypi_zig=cli_use_pypi_zig,
            abi3=abi3,
            abi3_version=abi3_version,
            abi3_cli=cli_abi3,
            abi3_version_cli=cli_abi3_version is not None,
        )
        config_target = _update_uv_config_settings(project_root, uv_settings)
        if config_target is not None:
            out.verbose_detail("uv config file", config_target)
            if uv_settings:
                out.verbose_detail(
                    "uv config settings",
                    ", ".join(f"{key}={value}" for key, value in uv_settings.items()),
                )
        else:
            out.warning(
                "Could not record build settings in pyproject.toml (a uv.toml "
                "may take precedence or [project] name may be missing); the "
                "next `uv run` may reinstall the editable package."
            )
            _append_develop_config_settings(
                cmd,
                release=release,
                optimize=optimize,
                module_name=module_name,
                lib_path=lib_path,
                package_dir=package_dir,
                ext_suffix=ext_suffix,
                zig_target=zig_target,
                python_include=python_include,
                build_step=build_step,
                skip_build=skip_build,
                no_init=no_init,
                force_init=force_init,
                project_root=project_root,
                use_pypi_zig=use_pypi_zig,
                abi3=abi3,
                abi3_version=abi3_version,
            )
    else:
        _append_develop_config_settings(
            cmd,
            release=release,
            optimize=optimize,
            module_name=module_name,
            lib_path=lib_path,
            package_dir=package_dir,
            ext_suffix=ext_suffix,
            zig_target=zig_target,
            python_include=python_include,
            build_step=build_step,
            skip_build=skip_build,
            no_init=no_init,
            force_init=force_init,
            project_root=project_root,
            use_pypi_zig=use_pypi_zig,
            abi3=abi3,
            abi3_version=abi3_version,
        )

    for arg in pip_args:
        cmd.append(arg)

    out.verbose_cmd(cmd)
    subprocess.run(cmd, check=True, cwd=project_root)
    out.success("Editable install complete")


def _append_develop_config_settings(
    cmd: list[str],
    *,
    release: bool,
    optimize: str | None,
    module_name: str | None,
    lib_path: Path | None,
    package_dir: Path | None,
    ext_suffix: str | None,
    zig_target: str | None,
    python_include: str | None,
    build_step: str | None,
    skip_build: bool,
    no_init: bool,
    force_init: bool,
    project_root: Path,
    use_pypi_zig: bool,
    abi3: bool,
    abi3_version: str | None,
) -> None:
    if release:
        _add_config_setting(cmd, "release", True)
        _add_config_setting(cmd, "optimize", optimize)
    else:
        _add_config_setting(cmd, "debug", True)
    _add_config_setting(cmd, "module-name", module_name)
    _add_config_setting(cmd, "lib", _path_str(lib_path))
    _add_config_setting(cmd, "package-dir", _path_str(package_dir))
    _add_config_setting(cmd, "ext-suffix", ext_suffix)
    _add_config_setting(cmd, "zig-target", zig_target)
    _add_config_setting(cmd, "python-include", python_include)
    _add_config_setting(cmd, "build-step", build_step)
    _add_config_setting(cmd, "skip-build", skip_build)
    _add_config_setting(cmd, "no-init", no_init)
    _add_config_setting(cmd, "force-init", force_init)
    _add_config_setting(cmd, "project-dir", str(project_root))
    _add_config_setting(cmd, "use-pypi-zig", use_pypi_zig)
    _add_config_setting(cmd, "abi3", abi3)
    _add_config_setting(cmd, "abi3-version", abi3_version)


def _build_uv_config_settings(
    *,
    release: bool,
    optimize: str | None,
    optimize_cli: bool,
    module_name: str | None,
    lib_path: Path | None,
    package_dir: Path | None,
    ext_suffix: str | None,
    zig_target: str | None,
    python_include: str | None,
    skip_build: bool,
    no_init: bool,
    force_init: bool,
    use_pypi_zig: bool,
    abi3: bool,
    abi3_version: str | None,
    abi3_cli: bool,
    abi3_version_cli: bool,
) -> dict[str, str]:
    """Build the PEP 517 settings that must persist for a uv project.

    Values already stored in ``[tool.alloconda]`` are read by the build backend
    directly, so only CLI overrides and the debug/release mode are recorded.
    The resulting dict is persisted to ``[tool.uv.config-settings-package]`` so
    ``uv run`` sees the same settings and does not reinstall the project.
    """
    settings: dict[str, str] = {}
    if release:
        settings["release"] = "true"
        if optimize_cli and optimize is not None:
            settings["optimize"] = optimize
    else:
        settings["debug"] = "true"
    if module_name is not None:
        settings["module-name"] = module_name
    if lib_path is not None:
        settings["lib"] = str(lib_path)
    if package_dir is not None:
        settings["package-dir"] = str(package_dir)
    if ext_suffix is not None:
        settings["ext-suffix"] = ext_suffix
    if zig_target is not None:
        settings["zig-target"] = zig_target
    if python_include is not None:
        settings["python-include"] = python_include
    if skip_build:
        settings["skip-build"] = "true"
    if no_init:
        settings["no-init"] = "true"
    if force_init:
        settings["force-init"] = "true"
    if use_pypi_zig:
        settings["use-pypi-zig"] = "true"
    if abi3 and (abi3_cli or abi3_version_cli):
        settings["abi3"] = "true"
        if abi3_version is not None:
            settings["abi3-version"] = abi3_version
    return settings


def _normalize_uv_package_name(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name).lower()


def _read_pyproject(path: Path) -> dict[str, Any] | None:
    try:
        data = tomllib.loads(path.read_text(encoding="utf-8"))
    except OSError, tomllib.TOMLDecodeError:
        return None
    return data


def _workspace_pattern_matches(rel_path: str, pattern: str) -> bool:
    value = pattern.strip().replace("\\", "/").strip("/")
    while value.startswith("./"):
        value = value[2:]
    if not value:
        return rel_path == ""
    if any(char in value for char in "*?["):
        if PurePosixPath(rel_path).match(value):
            return True
        return fnmatch.fnmatchcase(rel_path, value)
    return rel_path == value or rel_path.startswith(f"{value}/")


def _is_workspace_member(
    project_root: Path, workspace_root: Path, workspace: dict[str, Any]
) -> bool:
    try:
        rel_path = project_root.relative_to(workspace_root).as_posix()
    except ValueError:
        return False
    if rel_path in {"", "."}:
        return True
    exclude = workspace.get("exclude")
    if isinstance(exclude, list) and any(
        isinstance(pattern, str) and _workspace_pattern_matches(rel_path, pattern)
        for pattern in exclude
    ):
        return False
    members = workspace.get("members")
    if not isinstance(members, list):
        return False
    return any(
        isinstance(pattern, str) and _workspace_pattern_matches(rel_path, pattern)
        for pattern in members
    )


def _find_uv_workspace_root(project_root: Path) -> Path:
    """Return the uv workspace root that owns ``project_root``.

    uv uses the nearest ancestor ``pyproject.toml`` with
    ``[tool.uv.workspace]`` only when the project is not excluded; excluded or
    standalone projects keep their own configuration.
    """
    resolved = project_root.resolve()
    for directory in (resolved, *resolved.parents):
        pyproject = directory / "pyproject.toml"
        if not pyproject.is_file():
            continue
        data = _read_pyproject(pyproject)
        if data is None:
            continue
        tool = data.get("tool")
        uv = tool.get("uv") if isinstance(tool, dict) else None
        workspace = uv.get("workspace") if isinstance(uv, dict) else None
        if not isinstance(workspace, dict):
            continue
        if directory == resolved or _is_workspace_member(
            resolved, directory, workspace
        ):
            return directory
        return resolved
    return resolved


def _update_uv_config_settings(
    project_root: Path, settings: dict[str, str]
) -> Path | None:
    """Persist ``settings`` for uv project sync/run compatibility.

    uv records PEP 517 config settings in the installed package's
    ``uv_build.json`` and rebuilds when the next ``uv run``/``uv sync``
    computes a different config-settings map. Storing the equivalent settings
    in ``[tool.uv.config-settings-package]`` for the project makes ``uv run``
    consider the editable install fresh. Returns the updated pyproject path,
    or ``None`` when the settings could not be persisted.
    """
    project_pyproject = project_root / "pyproject.toml"
    project_data = _read_pyproject(project_pyproject)
    if project_data is None:
        return None
    project = project_data.get("project")
    raw_name = project.get("name") if isinstance(project, dict) else None
    if not isinstance(raw_name, str) or not raw_name.strip():
        return None
    name = raw_name.strip()
    target = _find_uv_workspace_root(project_root) / "pyproject.toml"
    if not target.is_file() or (target.parent / "uv.toml").is_file():
        return None
    try:
        doc = tomlkit.parse(target.read_text(encoding="utf-8"))
    except OSError, TOMLKitError:
        return None
    tool = doc.get("tool")
    if tool is None:
        tool = tomlkit.table()
        doc["tool"] = tool
    elif not isinstance(tool, dict):
        return None
    uv = tool.get("uv")
    if uv is None:
        uv = tomlkit.table()
        tool["uv"] = uv
    elif not isinstance(uv, dict):
        return None
    packages = uv.get("config-settings-package")
    if packages is None:
        packages = tomlkit.table()
        uv["config-settings-package"] = packages
    elif not isinstance(packages, dict):
        return None
    normalized_name = _normalize_uv_package_name(name)
    package_key = name
    for existing_key in packages:
        if _normalize_uv_package_name(str(existing_key)) == normalized_name:
            package_key = str(existing_key)
            break
    entry = packages.get(package_key)
    if entry is None:
        entry = tomlkit.inline_table()
        packages[package_key] = entry
    elif not isinstance(entry, dict):
        return None
    changed = False
    for key in _UV_CONFIG_PACKAGE_KEYS:
        if key not in settings and key in entry:
            del entry[key]
            changed = True
    for key, value in settings.items():
        if key not in _UV_CONFIG_PACKAGE_KEYS:
            continue
        if entry.get(key) != value:
            entry[key] = value
            changed = True
    if changed:
        try:
            target.write_text(tomlkit.dumps(doc), encoding="utf-8")
        except OSError:
            return None
    return target


def _venv_python(venv_dir: Path) -> Path:
    return venv_dir / "bin" / "python"


def _resolve_uv_python(project_root: Path) -> str:
    active = os.environ.get("VIRTUAL_ENV")
    if active:
        candidate = _venv_python(Path(active))
        if candidate.is_file():
            return str(candidate)

    project_venv = project_root / ".venv"
    candidate = _venv_python(project_venv)
    if candidate.is_file():
        return str(candidate)

    subprocess.run(["uv", "venv", str(project_venv)], check=True, cwd=project_root)
    return str(candidate)


def _add_config_setting(cmd: list[str], key: str, value: object) -> None:
    if isinstance(value, bool):
        if value:
            cmd.extend(["--config-settings", f"{key}=true"])
        return
    if value is None:
        return
    if value == "":
        cmd.extend(["--config-settings", f"{key}=true"])
    else:
        cmd.extend(["--config-settings", f"{key}={value}"])


def _path_str(path: Path | None) -> str | None:
    if path is None:
        return None
    return str(path)
