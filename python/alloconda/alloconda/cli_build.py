from pathlib import Path

import click

from . import cli_output as out
from .cli_helpers import (
    CLICK_OPTIMIZE_CHOICES,
    build_extension,
    config_bool,
    config_path,
    config_value,
    find_project_dir,
    read_tool_alloconda,
    resolve_abi3_cli_settings,
    resolve_optimize_mode,
    resolve_release_mode,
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
    "--project-dir",
    type=click.Path(path_type=Path, file_okay=False),
    help="Project root containing pyproject.toml",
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
@click.option("--no-init", is_flag=True, help="Skip __init__.py generation")
@click.option("--force-init", is_flag=True, help="Overwrite existing __init__.py")
@click.option(
    "--use-pypi-zig",
    is_flag=True,
    help="Use ziglang PyPI package instead of system zig",
)
def build(
    release: bool,
    debug: bool,
    optimize: str | None,
    module_name: str | None,
    lib_path: Path | None,
    package_dir: Path | None,
    project_dir: Path | None,
    ext_suffix: str | None,
    zig_target: str | None,
    python_include: str | None,
    abi3: bool,
    abi3_version: str | None,
    no_init: bool,
    force_init: bool,
    use_pypi_zig: bool,
) -> None:
    """Build a Zig extension and install it into a package directory."""
    out.verbose("Starting build command")
    if project_dir is not None:
        project_root = project_dir.expanduser().resolve()
        if not (project_root / "pyproject.toml").is_file():
            raise click.ClickException(
                f"pyproject.toml not found in project directory: {project_root}"
            )
    else:
        project_root = find_project_dir(package_dir or Path.cwd())
    build_root = project_root or Path.cwd()
    out.verbose_detail("project root", project_root or "(not found)")
    out.verbose_detail("build root", build_root)
    config = read_tool_alloconda(project_root, package_dir)

    module_name = module_name or config_value(config, "module-name")
    lib_path = lib_path or config_path(config, project_root, "lib")
    package_dir = package_dir or config_path(config, project_root, "package-dir")
    ext_suffix = ext_suffix or config_value(config, "ext-suffix")
    zig_target = zig_target or config_value(config, "zig-target")
    python_include = python_include or config_value(config, "python-include")
    build_step = config_value(config, "build-step")
    no_init = no_init or config_bool(config, "no-init")
    force_init = force_init or config_bool(config, "force-init")
    use_pypi_zig = use_pypi_zig or config_bool(config, "use-pypi-zig")
    abi3, abi3_version = resolve_abi3_cli_settings(
        abi3_flag=abi3,
        abi3_version_flag=abi3_version,
        config=config,
    )
    release = resolve_release_mode(
        release_flag=release,
        debug_flag=debug,
        config=config,
        default_release=True,
    )
    optimize = resolve_optimize_mode(
        release=release,
        optimize_flag=optimize,
        config=config,
    )

    dst = build_extension(
        release=release,
        optimize=optimize,
        module_name=module_name,
        lib_path=lib_path,
        package_dir=package_dir,
        ext_suffix=ext_suffix,
        zig_target=zig_target,
        python_include=python_include,
        build_step=build_step,
        no_init=no_init,
        force_init=force_init,
        workdir=build_root,
        use_pypi_zig=use_pypi_zig,
        abi3=abi3,
        abi3_version=abi3_version,
    )
    out.success(f"Built extension: {out.path_style(dst.name)}")
    if out.is_verbose():
        out.verbose_detail("full path", dst)
