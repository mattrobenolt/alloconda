from __future__ import annotations

import base64
import csv
import hashlib
import io
import json
import re
import zipfile
from pathlib import Path
from typing import TypedDict

import click

from . import cli_output as out
from .cli_helpers import (
    detect_module_name,
    get_extension_suffix,
    normalize_dist_name,
    resolve_library_path,
    resolve_package_dir,
)

EXTENSION_ENDINGS = (".so", ".dylib")
DIST_INFO_FILES = ("WHEEL", "METADATA", "RECORD")


class WheelInspection(TypedDict):
    wheel: str
    extension_suffix: str
    dist_info_dir: str | None
    dist_info_files: list[str]
    extension_files: list[str]
    metadata: dict[str, str] | None
    wheel_tags: list[str]
    filename_tags: dict[str, str]
    record_entries: int
    record_verified: bool
    warnings: list[str]
    valid: bool
    errors: list[str]


@click.command()
@click.option("--verify", is_flag=True, help="Exit non-zero if validation fails")
@click.option(
    "--json", "as_json", is_flag=True, help="Emit machine-readable JSON output"
)
@click.argument(
    "wheel_args",
    nargs=-1,
    type=click.Path(path_type=Path),
)
def inspect(
    wheel_args: tuple[Path, ...],
    verify: bool,
    as_json: bool,
) -> None:
    """Inspect wheel files and print derived metadata."""
    wheel_list = list(wheel_args)
    if not wheel_list:
        raise click.ClickException("Provide one or more wheel paths.")

    out.verbose(f"Inspecting {len(wheel_list)} wheel(s)")

    results: list[dict[str, object]] = []
    for wheel_path in wheel_list:
        if not wheel_path.exists():
            raise click.ClickException(f"Wheel not found: {wheel_path}")
        if wheel_path.suffix != ".whl":
            raise click.ClickException(
                f"Not a wheel file: {wheel_path} (use inspect-lib for libraries)"
            )
        data: dict[str, object] = dict(inspect_wheel(wheel_path, verify))
        results.append(data)

    if as_json:
        payload: object = results[0] if len(results) == 1 else results
        click.echo(json.dumps(payload, indent=2, sort_keys=True))
        return

    for index, data in enumerate(results):
        if index:
            click.echo()
        print_human(data, verify)


@click.command("inspect-lib")
@click.argument(
    "lib_args",
    nargs=-1,
    type=click.Path(path_type=Path),
)
@click.option("--module", "module_name", help="Override module name (PyInit_*)")
@click.option(
    "--package-dir",
    type=click.Path(path_type=Path, file_okay=False),
    help="Python package directory to inspect",
)
@click.option(
    "--json", "as_json", is_flag=True, help="Emit machine-readable JSON output"
)
def inspect_lib(
    lib_args: tuple[Path, ...],
    module_name: str | None,
    package_dir: Path | None,
    as_json: bool,
) -> None:
    """Inspect a built library and print derived metadata."""
    out.verbose(f"Inspecting {len(lib_args) if lib_args else 1} library(ies)")
    libs = (
        [resolve_library_path(path) for path in lib_args]
        if lib_args
        else [resolve_library_path(None)]
    )
    base: dict[str, object] = {"extension_suffix": get_extension_suffix()}
    results: list[dict[str, object]] = []
    for lib in libs:
        data = dict(base)
        resolved_module = module_name or detect_module_name(lib)
        data.update(inspect_library(lib, resolved_module, package_dir))
        results.append(data)

    if as_json:
        payload: object = results[0] if len(results) == 1 else results
        click.echo(json.dumps(payload, indent=2, sort_keys=True))
        return

    for index, data in enumerate(results):
        if index:
            click.echo()
        print_human(data, False)


def inspect_library(
    lib_path: Path,
    module_name: str,
    package_dir: Path | None,
) -> dict[str, object]:
    info: dict[str, object] = {
        "library": str(lib_path),
        "module_name": module_name,
    }
    try:
        pkg = resolve_package_dir(package_dir)
    except click.ClickException:
        pkg = package_dir
    if pkg:
        info["package_dir"] = str(pkg)
    return info


def inspect_wheel(wheel_path: Path, verify: bool) -> WheelInspection:
    errors: list[str] = []
    warnings: list[str] = []
    dist_info_dir: str | None = None
    dist_info_files: list[str] = []
    extension_files: list[str] = []
    metadata: dict[str, str] | None = None
    wheel_tags: list[str] = []
    filename_tags = parse_wheel_filename(wheel_path.name)
    record_entries = 0
    record_verified = False

    try:
        with zipfile.ZipFile(wheel_path) as zf:
            (
                dist_info_dir,
                dist_info_files,
                extension_files,
                metadata,
                wheel_tags,
                record_entries,
                record_verified,
            ) = _inspect_wheel_zip(
                wheel_path,
                zf,
                filename_tags,
                errors,
                warnings,
            )
    except zipfile.BadZipFile as exc:
        errors.append(f"invalid wheel archive: {exc}")

    if verify and errors:
        raise click.ClickException("Wheel validation failed: " + "; ".join(errors))

    extension_suffix = (
        _extension_suffix_from_files(extension_files) or get_extension_suffix()
    )
    return {
        "wheel": str(wheel_path),
        "extension_suffix": extension_suffix,
        "dist_info_dir": dist_info_dir,
        "dist_info_files": dist_info_files,
        "extension_files": extension_files,
        "metadata": metadata,
        "wheel_tags": wheel_tags,
        "filename_tags": filename_tags,
        "record_entries": record_entries,
        "record_verified": record_verified,
        "warnings": warnings,
        "valid": not errors,
        "errors": errors,
    }


def _inspect_wheel_zip(
    wheel_path: Path,
    zf: zipfile.ZipFile,
    filename_tags: dict[str, str],
    errors: list[str],
    warnings: list[str],
) -> tuple[
    str | None,
    list[str],
    list[str],
    dict[str, str] | None,
    list[str],
    int,
    bool,
]:
    names = zf.namelist()

    seen: set[str] = set()
    duplicates: list[str] = []
    for name in names:
        if name in seen:
            duplicates.append(name)
        seen.add(name)
    if duplicates:
        errors.append(
            "duplicate archive entries: " + ", ".join(sorted(set(duplicates)))
        )

    unsafe_entries: list[str] = []
    for name in sorted(seen):
        reason = _unsafe_archive_path(name)
        if reason is not None:
            unsafe_entries.append(f"{name!r} ({reason})")
    if unsafe_entries:
        errors.append("unsafe archive paths: " + ", ".join(unsafe_entries))

    file_names = sorted(name for name in names if not name.endswith("/"))
    file_name_set = set(file_names)

    dist_info_dirs = sorted(
        {
            name.split("/", 1)[0]
            for name in names
            if "/" in name and name.split("/", 1)[0].endswith(".dist-info")
        }
    )
    dist_info_dir = dist_info_dirs[0] if len(dist_info_dirs) == 1 else None
    if not dist_info_dirs:
        errors.append("missing .dist-info directory")
    elif len(dist_info_dirs) > 1:
        errors.append(
            "multiple .dist-info directories found: " + ", ".join(dist_info_dirs)
        )

    dist_info_files: list[str] = []
    if dist_info_dir:
        prefix = f"{dist_info_dir}/"
        dist_info_files = sorted(name for name in file_names if name.startswith(prefix))

    missing: list[str] = []
    if dist_info_dir:
        for filename in DIST_INFO_FILES:
            if f"{dist_info_dir}/{filename}" not in file_name_set:
                missing.append(f".dist-info/{filename}")
    else:
        missing = [f".dist-info/{filename}" for filename in DIST_INFO_FILES]
    if missing:
        errors.append(f"missing files: {', '.join(missing)}")

    extension_files = sorted(
        name for name in file_names if name.endswith(EXTENSION_ENDINGS)
    )
    if not extension_files:
        errors.append("missing extension module")

    metadata: dict[str, str] | None = None
    wheel_tags: list[str] = []
    if dist_info_dir:
        metadata_text = _read_zip_text(zf, f"{dist_info_dir}/METADATA")
        if metadata_text is None:
            errors.append("missing METADATA file")
        else:
            metadata = parse_metadata(metadata_text)

        wheel_text = _read_zip_text(zf, f"{dist_info_dir}/WHEEL")
        if wheel_text is None:
            errors.append("missing WHEEL file")
        else:
            wheel_headers = _parse_headers(wheel_text)
            wheel_tags = parse_wheel_tags(wheel_text)
            if not wheel_tags:
                errors.append("WHEEL file has no Tag entries")
            for tag in wheel_tags:
                if _parse_tag(tag) is None:
                    errors.append(f"invalid WHEEL Tag: {tag}")

            wheel_version = wheel_headers.get("Wheel-Version")
            if wheel_version is None:
                errors.append("WHEEL file is missing Wheel-Version")
            elif not wheel_version.startswith("1."):
                warnings.append(f"unexpected Wheel-Version: {wheel_version}")

            root_is_purelib = wheel_headers.get("Root-Is-Purelib")
            if root_is_purelib is None:
                errors.append("WHEEL file is missing Root-Is-Purelib")
            elif root_is_purelib.lower() not in {"true", "false"}:
                errors.append(f"invalid WHEEL Root-Is-Purelib value: {root_is_purelib}")
            elif root_is_purelib.lower() == "true" and extension_files:
                warnings.append(
                    "WHEEL Root-Is-Purelib is true but wheel contains extension modules"
                )

    if not filename_tags:
        errors.append(f"could not parse wheel filename: {wheel_path.name}")
    else:
        _validate_filename_metadata(filename_tags, metadata, errors)
        _validate_filename_wheel_tags(filename_tags, wheel_tags, errors)
        if dist_info_dir:
            expected_from_filename = (
                f"{normalize_dist_name(filename_tags['distribution'])}-"
                f"{filename_tags['version']}.dist-info"
            )
            if dist_info_dir.lower() != expected_from_filename.lower():
                errors.append("dist-info directory does not match wheel filename")

    if metadata and dist_info_dir:
        name = metadata.get("Name")
        version = metadata.get("Version")
        if name and version:
            expected = f"{normalize_dist_name(name)}-{version}.dist-info"
            if dist_info_dir.lower() != expected.lower():
                errors.append("dist-info directory does not match metadata")

    record_entries = 0
    record_verified = False
    if dist_info_dir:
        record_name = f"{dist_info_dir}/RECORD"
        if record_name in file_name_set:
            record_text = _read_zip_text(zf, record_name)
            if record_text is None:
                errors.append("could not read RECORD file")
            else:
                record_entries, record_verified = _verify_record(
                    zf, record_name, record_text, file_names, errors, warnings
                )

    return (
        dist_info_dir,
        dist_info_files,
        extension_files,
        metadata,
        wheel_tags,
        record_entries,
        record_verified,
    )


def _extension_suffix_from_files(extension_files: list[str]) -> str | None:
    """Derive the extension suffix from the wheel's archived extension file."""
    for entry in extension_files:
        basename = entry.rsplit("/", 1)[-1]
        separator = basename.find(".")
        if separator >= 0:
            suffix = basename[separator:]
            if suffix:
                return suffix
    return None


def _validate_filename_metadata(
    filename_tags: dict[str, str],
    metadata: dict[str, str] | None,
    errors: list[str],
) -> None:
    if metadata is None:
        return
    meta_name = metadata.get("Name")
    meta_version = metadata.get("Version")
    if not meta_name:
        errors.append("METADATA is missing Name")
    elif _normalized_name(meta_name) != _normalized_name(filename_tags["distribution"]):
        errors.append(
            "filename distribution does not match metadata: "
            f"{filename_tags['distribution']} != {meta_name}"
        )
    if not meta_version:
        errors.append("METADATA is missing Version")
    elif meta_version != filename_tags["version"]:
        errors.append(
            "filename version does not match metadata: "
            f"{filename_tags['version']} != {meta_version}"
        )


def _validate_filename_wheel_tags(
    filename_tags: dict[str, str],
    wheel_tags: list[str],
    errors: list[str],
) -> None:
    if not wheel_tags:
        return
    filename_set = _expand_filename_tags(filename_tags)
    wheel_set = set(wheel_tags)
    if filename_set - wheel_set:
        errors.append("filename tag missing from WHEEL tags")
    extra_tags = sorted(wheel_set - filename_set)
    if extra_tags:
        errors.append("WHEEL tags missing from filename: " + ", ".join(extra_tags))


def _expand_filename_tags(filename_tags: dict[str, str]) -> set[str]:
    python_tags = filename_tags["python_tag"].split(".")
    abi_tags = filename_tags["abi_tag"].split(".")
    platform_tags = filename_tags["platform_tag"].split(".")
    return {
        f"{python_tag}-{abi_tag}-{platform_tag}"
        for python_tag in python_tags
        for abi_tag in abi_tags
        for platform_tag in platform_tags
    }


def _normalized_name(name: str) -> str:
    return normalize_dist_name(name).lower()


def _parse_tag(tag: str) -> tuple[str, str, str] | None:
    parts = tag.split("-")
    if len(parts) != 3 or any(not part for part in parts):
        return None
    return parts[0], parts[1], parts[2]


def _parse_headers(text: str) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in text.splitlines():
        if not line or line[0].isspace() or ":" not in line:
            continue
        key, value = line.split(":", 1)
        values.setdefault(key.strip(), value.strip())
    return values


def _verify_record(
    zf: zipfile.ZipFile,
    record_name: str,
    record_text: str,
    file_names: list[str],
    errors: list[str],
    warnings: list[str],
) -> tuple[int, bool]:
    actual_files = set(file_names)
    entries: dict[str, tuple[str, str]] = {}
    ok = True

    for line_number, row in enumerate(csv.reader(io.StringIO(record_text)), start=1):
        if not row:
            continue
        if len(row) != 3:
            errors.append(
                f"RECORD line {line_number} has {len(row)} columns; expected 3"
            )
            ok = False
            continue
        path = row[0]
        hash_value = row[1].strip()
        size_value = row[2].strip()
        if not path:
            errors.append(f"RECORD line {line_number} has an empty path")
            ok = False
            continue
        unsafe = _unsafe_archive_path(path)
        if unsafe is not None:
            errors.append(f"RECORD contains unsafe path {path!r}: {unsafe}")
            ok = False
            continue
        if path in entries:
            errors.append(f"RECORD has duplicate entry for: {path}")
            ok = False
            continue
        entries[path] = (hash_value, size_value)

    extra = sorted(path for path in entries if path not in actual_files)
    if extra:
        errors.append("RECORD references missing files: " + ", ".join(extra))
        ok = False

    if record_name not in entries:
        errors.append(f"RECORD is missing its own entry: {record_name}")
        ok = False

    missing = sorted(
        path for path in actual_files if path not in entries and path != record_name
    )
    if missing:
        errors.append("RECORD is missing entries for: " + ", ".join(missing))
        ok = False

    for path, (hash_value, size_value) in entries.items():
        if path not in actual_files:
            continue
        if not hash_value and not size_value:
            if path != record_name:
                warnings.append(f"RECORD entry for {path} has no hash or size")
            continue
        try:
            data = zf.read(path)
        except (KeyError, OSError, RuntimeError, zipfile.BadZipFile) as exc:
            errors.append(f"could not read {path} from wheel: {exc}")
            ok = False
            continue

        if size_value:
            try:
                expected_size = int(size_value)
            except ValueError:
                errors.append(f"invalid RECORD size for {path}: {size_value!r}")
                ok = False
            else:
                if expected_size != len(data):
                    errors.append(
                        f"RECORD size mismatch for {path}: expected "
                        f"{expected_size}, got {len(data)}"
                    )
                    ok = False

        if hash_value:
            if "=" not in hash_value:
                errors.append(f"invalid RECORD hash for {path}: {hash_value!r}")
                ok = False
            else:
                algorithm, _, expected_digest = hash_value.partition("=")
                algorithm = algorithm.strip().lower()
                try:
                    digest = hashlib.new(algorithm, data).digest()
                except ValueError, TypeError:
                    warnings.append(
                        f"cannot verify RECORD hash algorithm {algorithm!r} for {path}"
                    )
                else:
                    actual_digest = (
                        base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
                    )
                    if actual_digest != expected_digest.rstrip("="):
                        errors.append(f"RECORD hash mismatch for {path}")
                        ok = False
        elif path != record_name:
            warnings.append(f"RECORD entry for {path} has no hash")

    return len(entries), ok


def _unsafe_archive_path(name: str) -> str | None:
    if not name:
        return "empty path"
    if "\x00" in name:
        return "contains NUL byte"
    if "\\" in name:
        return "contains backslash"
    if name.startswith("/"):
        return "absolute path"
    if re.match(r"^[A-Za-z]:", name):
        return "absolute path"
    parts = name.split("/")
    if name.endswith("/"):
        parts = parts[:-1]
    if any(part in {"", ".", ".."} for part in parts):
        return "path traversal or non-normalized path"
    return None


def _read_zip_text(zf: zipfile.ZipFile, name: str) -> str | None:
    try:
        raw = zf.read(name)
    except KeyError:
        return None
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return None


def parse_metadata(text: str) -> dict[str, str]:
    values: dict[str, str] = {}
    current_key: str | None = None
    for line in text.splitlines():
        if not line.strip():
            current_key = None
            continue
        if line[0].isspace() and current_key:
            values[current_key] += "\n" + line.strip()
            continue
        if ":" not in line:
            continue
        key, value = line.split(":", 1)
        values[key.strip()] = value.strip()
        current_key = key.strip()
    return values


def parse_wheel_tags(text: str) -> list[str]:
    tags = []
    for line in text.splitlines():
        if line.startswith("Tag:"):
            tags.append(line.split(":", 1)[1].strip())
    return tags


def parse_wheel_filename(filename: str) -> dict[str, str]:
    if not filename.endswith(".whl"):
        return {}
    stem = filename[:-4]
    parts = stem.split("-")
    if len(parts) < 5:
        return {}
    python_tag, abi_tag, platform_tag = parts[-3:]
    if any(
        not component
        for tag in (python_tag, abi_tag, platform_tag)
        for component in tag.split(".")
    ):
        return {}

    prefix = parts[:-3]
    build_tag: str | None = None
    if len(prefix) == 2:
        distribution, version = prefix
    elif len(prefix) == 3 and prefix[1][:1].isdigit() and prefix[2][:1].isdigit():
        distribution, version, build_tag = prefix
    else:
        distribution = "-".join(parts[:-4])
        version = parts[-4]
    if not distribution or not version:
        return {}

    result = {
        "distribution": distribution,
        "version": version,
        "python_tag": python_tag,
        "abi_tag": abi_tag,
        "platform_tag": platform_tag,
    }
    if build_tag is not None:
        result["build_tag"] = build_tag
    return result


def print_human(data: dict[str, object], verify: bool = False) -> None:
    if "wheel" in data:
        wheel_path = str(data["wheel"])
        out.section(f"Wheel: {out.path_style(wheel_path)}")

        out.key_value("Extension suffix", data["extension_suffix"])

        metadata = data.get("metadata")
        if isinstance(metadata, dict):
            for key in ("Name", "Version"):
                value = metadata.get(key)
                if value:
                    out.key_value(key, value)

        wheel_tags = data.get("wheel_tags")
        if isinstance(wheel_tags, list) and wheel_tags:
            out.key_value("Wheel tags", ", ".join(str(tag) for tag in wheel_tags))

        filename_tags = data.get("filename_tags")
        if isinstance(filename_tags, dict) and filename_tags:
            out.key_value(
                "Filename tags",
                f"{filename_tags.get('python_tag')}-"
                f"{filename_tags.get('abi_tag')}-"
                f"{filename_tags.get('platform_tag')}",
            )

        extension_files = data.get("extension_files")
        dist_info_files = data.get("dist_info_files")
        ext_count = len(extension_files) if isinstance(extension_files, list) else 0
        dist_count = len(dist_info_files) if isinstance(dist_info_files, list) else 0

        out.key_value("Extension files", ext_count)
        out.key_value("Dist-info files", dist_count)

        if data.get("dist_info_dir"):
            out.key_value("Dist-info directory", data["dist_info_dir"])

        record_entries = data.get("record_entries")
        if isinstance(record_entries, int):
            out.key_value("RECORD entries", record_entries)
            out.key_value(
                "RECORD verified",
                "yes" if data.get("record_verified") else "no",
            )

        errors = data.get("errors")
        if isinstance(errors, list) and errors:
            out.warning(f"Validation errors: {len(errors)}")
            for error in errors:
                out.bullet(str(error), indent=1)

        warnings = data.get("warnings")
        if isinstance(warnings, list) and warnings:
            out.warning(f"Warnings: {len(warnings)}")
            for warning in warnings:
                out.bullet(str(warning), indent=1)

        if data.get("valid") is not False:
            out.success("Wheel is valid")

        if out.is_verbose():
            if isinstance(extension_files, list):
                out.verbose("\nExtension files:")
                for f in extension_files:
                    out.bullet(str(f), indent=1)
            if isinstance(dist_info_files, list):
                out.verbose("\nDist-info files:")
                for f in dist_info_files:
                    out.bullet(str(f), indent=1)
        return

    out.section(f"Library: {out.path_style(str(data.get('library')))}")
    out.key_value("Extension suffix", data["extension_suffix"])
    out.key_value("Module name", data.get("module_name"))
    if "package_dir" in data:
        out.key_value("Package directory", out.path_style(str(data.get("package_dir"))))
