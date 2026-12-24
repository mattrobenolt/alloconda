import base64
import hashlib
import shutil
import sys
import tempfile
import zipfile
from dataclasses import dataclass
from pathlib import Path

import click

from .cli_helpers import (
    DEFAULT_ABI3_MIN_VERSION,
    ProjectMetadata,
    copy_generated_stub,
    detect_module_name,
    find_generated_stub,
    find_project_dir,
    format_contact_address,
    lib_suffix_for_target,
    normalize_dist_name,
    normalize_python_version,
    python_tag_for_version,
    read_project_metadata,
    resolve_abi3_min_version,
    resolve_extension_suffix,
    resolve_library_path,
    resolve_license_file,
    resolve_package_dir,
    resolve_pbs_target,
    resolve_platform_tag,
    resolve_zig_target,
    run_zig_build,
    should_include_path,
    write_init_py,
)
from .pbs import (
    cache_root,
    fetch_and_extract,
    fetch_release_assets,
    find_cached_entry,
    select_asset,
)


@dataclass(frozen=True)
class WheelOptions:
    python_tag: str
    abi_tag: str
    platform_tag: str
    ext_suffix: str
    out_dir: Path
    no_init: bool
    force_init: bool
    include: list[str] | None
    exclude: list[str] | None
    stub_source: Path | None = None


def build_wheel(
    *,
    release: bool,
    optimize: str | None,
    zig_target: str | None,
    lib_path: Path | None,
    module_name: str | None,
    package_dir: Path | None,
    python_version: str | None,
    pbs_target: str | None,
    python_cache: Path | None,
    ext_suffix: str | None,
    out_dir: Path | None,
    project_dir: Path | None,
    python_tag: str | None,
    abi_tag: str | None,
    platform_tag: str | None,
    manylinux: str | None,
    musllinux: str | None,
    arch: str | None,
    build_step: str | None,
    no_init: bool,
    force_init: bool,
    skip_build: bool,
    include: list[str] | None,
    exclude: list[str] | None,
    fetch: bool = True,
    use_pypi_zig: bool = False,
    abi3: bool = False,
    abi3_version: str | None = None,
) -> Path:
    abi3_min_version = None
    if abi3:
        abi3_min_version = resolve_abi3_min_version(abi3_version, python_version)

    zig_target = resolve_zig_target(zig_target, manylinux, musllinux, arch)
    if abi3 and python_version is None and zig_target is not None:
        # Cross-compiling ABI3 needs headers matching the target minimum so the
        # limited API declarations and platform config are consistent.
        python_version = abi3_min_version

    python_include = None
    if python_version:
        platform = resolve_platform_tag(platform_tag, manylinux, musllinux, arch)
        target = resolve_pbs_target(pbs_target, platform, manylinux, musllinux, arch)
        cache_dir = cache_root(python_cache)
        entry = find_cached_entry(cache_dir, python_version, target)
        if entry is None:
            if not fetch:
                raise click.ClickException(
                    "Python headers not cached. Run with --fetch or: "
                    f"alloconda python fetch --version {python_version} --pbs-target {target}"
                )
            assets = fetch_release_assets()
            asset = select_asset(assets, python_version, target)
            entry = fetch_and_extract(asset, cache_dir, force=False, show_progress=True)
        python_include = str(entry.include_dir)
        if ext_suffix is None and not abi3:
            ext_suffix = entry.ext_suffix

    base_for_package = project_dir or Path.cwd()
    package_dir = resolve_package_dir(package_dir, base_dir=base_for_package)
    build_root = project_dir or find_project_dir(package_dir) or Path.cwd()

    if not skip_build:
        run_zig_build(
            release,
            zig_target,
            python_include,
            build_step=build_step,
            optimize=optimize,
            workdir=build_root,
            use_pypi_zig=use_pypi_zig,
            abi3=abi3,
            abi3_version=abi3_min_version,
        )

    metadata = read_project_metadata(project_dir, package_dir)

    if not abi3 and python_version and python_tag is None:
        parts = python_version.split(".")
        if len(parts) >= 2:
            python_tag = f"cp{parts[0]}{parts[1]}"
            if abi_tag is None:
                abi_tag = python_tag

    tags = resolve_wheel_tags(
        python_tag=python_tag,
        abi_tag=abi_tag,
        platform_tag=platform_tag,
        manylinux=manylinux,
        musllinux=musllinux,
        arch=arch,
        abi3=abi3,
        abi3_min_version=abi3_min_version,
    )

    lib_suffix = lib_suffix_for_target(zig_target, tags.platform_tag)
    lib_path = resolve_library_path(
        lib_path,
        base_dir=build_root,
        lib_suffix=lib_suffix,
    )
    if module_name is None:
        module_name = detect_module_name(lib_path)

    if (
        tags.platform_tag != platform_tag
        and ext_suffix is None
        and not abi3
        and (manylinux or musllinux)
    ):
        click.echo(
            "Warning: using host extension suffix; pass --ext-suffix for cross builds."
        )

    wheel_opts = WheelOptions(
        python_tag=tags.python_tag,
        abi_tag=tags.abi_tag,
        platform_tag=tags.platform_tag,
        ext_suffix=resolve_extension_suffix(ext_suffix, abi3=abi3),
        out_dir=out_dir or (Path.cwd() / "dist"),
        no_init=no_init,
        force_init=force_init,
        include=include,
        exclude=exclude,
        stub_source=find_generated_stub(lib_path, module_name),
    )
    wheel_opts.out_dir.mkdir(parents=True, exist_ok=True)

    return assemble_wheel(
        lib_path=lib_path,
        module_name=module_name,
        package_dir=package_dir,
        metadata=metadata,
        opts=wheel_opts,
    )


@dataclass(frozen=True)
class WheelTags:
    python_tag: str
    abi_tag: str
    platform_tag: str


def resolve_wheel_tags(
    *,
    python_tag: str | None,
    abi_tag: str | None,
    platform_tag: str | None,
    manylinux: str | None,
    musllinux: str | None,
    arch: str | None,
    abi3: bool = False,
    abi3_min_version: str | None = None,
) -> WheelTags:
    if abi3:
        min_version = normalize_python_version(
            abi3_min_version or DEFAULT_ABI3_MIN_VERSION
        )
        py_tag = python_tag or python_tag_for_version(min_version)
        abi = abi_tag or "abi3"
    else:
        py_tag = python_tag or default_python_tag()
        abi = abi_tag or py_tag
    plat = resolve_platform_tag(platform_tag, manylinux, musllinux, arch)
    return WheelTags(py_tag, abi, plat)


def default_python_tag() -> str:
    impl = sys.implementation.name
    major = sys.version_info.major
    minor = sys.version_info.minor
    if impl == "cpython":
        return f"cp{major}{minor}"
    return f"{impl}{major}{minor}"


def assemble_wheel(
    *,
    lib_path: Path,
    module_name: str,
    package_dir: Path,
    metadata: ProjectMetadata,
    opts: WheelOptions,
) -> Path:
    dist_name = normalize_dist_name(metadata.name)
    wheel_name = f"{dist_name}-{metadata.version}-{opts.python_tag}-{opts.abi_tag}-{opts.platform_tag}.whl"
    wheel_path = opts.out_dir / wheel_name

    with tempfile.TemporaryDirectory() as tmp:
        staging = Path(tmp)
        staged_pkg = staging / package_dir.name
        copy_package_tree(
            package_dir, staged_pkg, opts.include, opts.exclude, module_name
        )

        ext_path = staged_pkg / f"{module_name}{opts.ext_suffix}"
        shutil.copy2(lib_path, ext_path)

        if not opts.no_init:
            write_init_py(staged_pkg, module_name, opts.force_init)
        if opts.stub_source is not None:
            copy_generated_stub(opts.stub_source, staged_pkg, module_name)

        dist_info = staging / f"{dist_name}-{metadata.version}.dist-info"
        dist_info.mkdir()

        (dist_info / "METADATA").write_text(format_metadata(metadata))
        (dist_info / "WHEEL").write_text(format_wheel(opts))
        copy_license_files(metadata, dist_info)

        write_record(staging, dist_info)

        with zipfile.ZipFile(wheel_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for path in sorted(staging.rglob("*")):
                if path.is_file():
                    zf.write(path, path.relative_to(staging).as_posix())

    return wheel_path


def copy_package_tree(
    src: Path,
    dst: Path,
    include: list[str] | None,
    exclude: list[str] | None,
    module_name: str,
) -> None:
    for path in sorted(src.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(src).as_posix()
        if "__pycache__" in path.parts:
            continue
        if path.suffix in {".pyc", ".pyo"}:
            continue
        # Skip extension modules matching our module name - the correct one is copied separately
        if path.suffix in {".so", ".dylib"} and path.name.startswith(module_name):
            continue
        if not should_include_path(rel, include, exclude):
            continue
        dest_path = dst / rel
        dest_path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, dest_path)


def copy_license_files(metadata: ProjectMetadata, dist_info: Path) -> None:
    """Copy matched project license files into ``<dist-info>/licenses/``."""
    if not metadata.license_files:
        return
    if metadata.project_root is None:
        raise ValueError(
            "Cannot copy license files: project root is not available in metadata"
        )
    licenses_dir = dist_info / "licenses"
    for rel_path in metadata.license_files:
        source = resolve_license_file(metadata.project_root, rel_path)
        destination = licenses_dir / rel_path
        destination.parent.mkdir(parents=True, exist_ok=True)
        try:
            shutil.copy2(source, destination)
        except OSError as exc:
            raise ValueError(
                f"Could not copy license file {rel_path!r} from {source}: {exc}"
            ) from exc


def _format_contact_fields(
    contacts: list[dict[str, str]], name_field: str, email_field: str
) -> list[str]:
    lines: list[str] = []
    for contact in contacts:
        name = contact.get("name")
        email = contact.get("email")
        if name and email:
            lines.append(f"{email_field}: {format_contact_address(name, email)}")
        elif name:
            lines.append(f"{name_field}: {name}")
        elif email:
            lines.append(f"{email_field}: {email}")
    return lines


def format_metadata(metadata: ProjectMetadata) -> str:
    metadata_version = (
        "2.4"
        if metadata.license_expression or metadata.license_files is not None
        else "2.1"
    )
    lines = [
        f"Metadata-Version: {metadata_version}",
        f"Name: {metadata.name}",
        f"Version: {metadata.version}",
    ]
    if metadata.summary:
        lines.append(f"Summary: {metadata.summary}")
    if metadata.description_content_type:
        lines.append(f"Description-Content-Type: {metadata.description_content_type}")
    if metadata.keywords:
        lines.append(f"Keywords: {','.join(metadata.keywords)}")
    lines.extend(_format_contact_fields(metadata.authors, "Author", "Author-email"))
    lines.extend(
        _format_contact_fields(metadata.maintainers, "Maintainer", "Maintainer-email")
    )
    if metadata.license_expression:
        lines.append(f"License-Expression: {metadata.license_expression}")
    elif metadata.license:
        lines.append(f"License: {metadata.license}")
    if metadata.license_files:
        for rel_path in metadata.license_files:
            lines.append(f"License-File: {rel_path}")
    for classifier in metadata.classifiers:
        lines.append(f"Classifier: {classifier}")
    if metadata.requires_python:
        lines.append(f"Requires-Python: {metadata.requires_python}")
    for dep in metadata.dependencies:
        lines.append(f"Requires-Dist: {dep}")
    for label, url in metadata.urls.items():
        lines.append(f"Project-URL: {label}, {url}")
    header = "\n".join(lines)
    if metadata.description is not None:
        body = metadata.description.rstrip("\r\n")
        if body:
            return f"{header}\n\n{body}\n"
        return f"{header}\n\n"
    return header + "\n"


def format_wheel_tags(
    python_tag: str,
    abi_tag: str,
    platform_tag: str,
    *,
    root_is_purelib: bool,
) -> str:
    return "\n".join(
        [
            "Wheel-Version: 1.0",
            "Generator: alloconda",
            f"Root-Is-Purelib: {'true' if root_is_purelib else 'false'}",
            f"Tag: {python_tag}-{abi_tag}-{platform_tag}",
            "",
        ]
    )


def format_wheel(opts: WheelOptions) -> str:
    return format_wheel_tags(
        opts.python_tag,
        opts.abi_tag,
        opts.platform_tag,
        root_is_purelib=False,
    )


def write_record(root: Path, dist_info: Path) -> None:
    record_path = dist_info / "RECORD"
    record_rel = record_path.relative_to(root).as_posix()
    entries: list[tuple[str, str, str]] = []

    for path in sorted(root.rglob("*")):
        if not path.is_file() or path == record_path:
            continue
        rel = path.relative_to(root).as_posix()
        digest, size = hash_file(path)
        entries.append((rel, digest, size))

    entries.append((record_rel, "", ""))
    entries.sort(key=lambda entry: entry[0])
    record_path.write_text("\n".join(",".join(row) for row in entries) + "\n")


def hash_file(path: Path) -> tuple[str, str]:
    data = path.read_bytes()
    digest = hashlib.sha256(data).digest()
    b64 = base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
    return f"sha256={b64}", str(len(data))
