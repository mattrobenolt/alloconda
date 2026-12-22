"""Tests for PEP 621 project metadata support in wheel METADATA."""

from __future__ import annotations

import zipfile
from pathlib import Path

import pytest

from alloconda.build_backend import prepare_metadata_for_build_wheel
from alloconda.cli_helpers import ProjectMetadata, read_project_metadata
from alloconda.wheel_builder import WheelOptions, assemble_wheel, format_metadata


def write_pyproject(
    root: Path,
    project_lines: list[str] | None = None,
    extra_tables: str = "",
) -> None:
    root.mkdir(parents=True, exist_ok=True)
    text = '[project]\nname = "demo"\nversion = "1.0.0"\n'
    if project_lines:
        text += "".join(line + "\n" for line in project_lines)
    if extra_tables:
        text += "\n" + extra_tables
    (root / "pyproject.toml").write_text(text, encoding="utf-8")


def write_files(root: Path, files: dict[str, str | bytes]) -> None:
    for rel_path, content in files.items():
        path = root / rel_path
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            path.write_bytes(content)
        else:
            path.write_text(content, encoding="utf-8")


def build_demo_wheel(root: Path, out_dir: Path, tmp_path: Path) -> Path:
    metadata = read_project_metadata(root, root / "demo")
    lib_path = tmp_path / "libdemo.so"
    lib_path.write_bytes(b"fake library")
    out_dir.mkdir(parents=True, exist_ok=True)
    return assemble_wheel(
        lib_path=lib_path,
        module_name="demo",
        package_dir=root / "demo",
        metadata=metadata,
        opts=WheelOptions(
            python_tag="cp315",
            abi_tag="cp315",
            platform_tag="manylinux_2_28_x86_64",
            ext_suffix=".so",
            out_dir=out_dir,
            no_init=True,
            force_init=False,
            include=None,
            exclude=None,
        ),
    )


def test_full_project_metadata_wheel_and_prepared_metadata(tmp_path: Path) -> None:
    root = tmp_path / "project"
    readme_text = "# Demo\n\nA demo project.\n\n## Features\n\n- Fast\n- Small\n"
    write_pyproject(
        root,
        [
            'description = "Demo project"',
            'license = "MIT AND Apache-2.0"',
            'license-files = ["LICENSE"]',
            'requires-python = ">=3.11"',
            'dependencies = ["click>=8", "httpx"]',
            'classifiers = ["Programming Language :: Python :: 3"]',
            'keywords = ["zig", "python", "extension"]',
            "authors = [",
            '  {name = "Alice Smith", email = "alice@example.com"},',
            '  {name = "Bob Jones"},',
            '  {email = "carol@example.com"},',
            "]",
            "maintainers = [",
            '  {name = "Maintainer One", email = "maint@example.com"},',
            '  {email = "maint2@example.com"},',
            "]",
            'readme = "README.md"',
        ],
        extra_tables=(
            "[project.urls]\n"
            'Homepage = "https://example.com"\n'
            'Repository = "https://github.com/example/demo"\n'
            'Issues = "https://github.com/example/demo/issues"\n'
        ),
    )
    write_files(
        root,
        {
            "LICENSE": "MIT\n",
            "README.md": readme_text,
            "demo/__init__.py": "",
        },
    )

    metadata = read_project_metadata(root, root / "demo")
    assert metadata.authors == [
        {"name": "Alice Smith", "email": "alice@example.com"},
        {"name": "Bob Jones"},
        {"email": "carol@example.com"},
    ]
    assert metadata.maintainers == [
        {"name": "Maintainer One", "email": "maint@example.com"},
        {"email": "maint2@example.com"},
    ]
    assert metadata.keywords == ["zig", "python", "extension"]
    assert metadata.urls == {
        "Homepage": "https://example.com",
        "Repository": "https://github.com/example/demo",
        "Issues": "https://github.com/example/demo/issues",
    }
    assert metadata.description == readme_text
    assert metadata.description_content_type == "text/markdown"

    metadata_text = format_metadata(metadata)
    header, body = metadata_text.split("\n\n", 1)
    assert body == readme_text
    assert header.splitlines() == [
        "Metadata-Version: 2.4",
        "Name: demo",
        "Version: 1.0.0",
        "Summary: Demo project",
        "Description-Content-Type: text/markdown",
        "Keywords: zig,python,extension",
        "Author-email: Alice Smith <alice@example.com>",
        "Author: Bob Jones",
        "Author-email: carol@example.com",
        "Maintainer-email: Maintainer One <maint@example.com>",
        "Maintainer-email: maint2@example.com",
        "License-Expression: MIT AND Apache-2.0",
        "License-File: LICENSE",
        "Classifier: Programming Language :: Python :: 3",
        "Requires-Python: >=3.11",
        "Requires-Dist: click>=8",
        "Requires-Dist: httpx",
        "Project-URL: Homepage, https://example.com",
        "Project-URL: Repository, https://github.com/example/demo",
        "Project-URL: Issues, https://github.com/example/demo/issues",
    ]

    wheel_path = build_demo_wheel(root, tmp_path / "dist", tmp_path)
    dist_info = "demo-1.0.0.dist-info"
    with zipfile.ZipFile(wheel_path) as zf:
        wheel_metadata = zf.read(f"{dist_info}/METADATA").decode("utf-8")
    assert wheel_metadata == metadata_text

    prepared_dir = tmp_path / "prepared"
    prepared_dir.mkdir()
    dist_info_name = prepare_metadata_for_build_wheel(
        str(prepared_dir),
        {"project-dir": str(root), "package-dir": str(root / "demo")},
    )
    prepared_metadata = (prepared_dir / dist_info_name / "METADATA").read_text(
        encoding="utf-8"
    )
    assert prepared_metadata == metadata_text


@pytest.mark.parametrize(
    ("readme_path", "expected_content_type"),
    [
        ("README.md", "text/markdown"),
        ("README.markdown", "text/markdown"),
        ("README.MD", "text/markdown"),
        ("README.rst", "text/x-rst"),
        ("README.RST", "text/x-rst"),
        ("README.txt", "text/plain"),
        ("README", "text/plain"),
        ("README.adoc", "text/plain"),
    ],
)
def test_readme_content_type_detection_from_path(
    tmp_path: Path, readme_path: str, expected_content_type: str
) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [f'readme = "{readme_path}"'])
    content = "Line one\nLine two\n"
    write_files(root, {readme_path: content})

    metadata = read_project_metadata(root, None)
    assert metadata.description == content
    assert metadata.description_content_type == expected_content_type

    metadata_text = format_metadata(metadata)
    assert metadata_text.endswith(
        f"Description-Content-Type: {expected_content_type}\n\n{content}"
    )


@pytest.mark.parametrize(
    ("readme_line", "expected_content_type", "expected_description", "expected_body"),
    [
        (
            'readme = {text = "# Inline"}',
            "text/plain",
            "# Inline",
            "# Inline\n",
        ),
        (
            'readme = {text = "# Inline", content-type = "text/markdown"}',
            "text/markdown",
            "# Inline",
            "# Inline\n",
        ),
        (
            'readme = {text = "# Inline\\n\\nBody\\n", content-type = "text/markdown"}',
            "text/markdown",
            "# Inline\n\nBody\n",
            "# Inline\n\nBody\n",
        ),
    ],
)
def test_readme_inline_text_table(
    tmp_path: Path,
    readme_line: str,
    expected_content_type: str,
    expected_description: str,
    expected_body: str,
) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [readme_line])

    metadata = read_project_metadata(root, None)
    assert metadata.description_content_type == expected_content_type
    assert metadata.description == expected_description

    metadata_text = format_metadata(metadata)
    header, body = metadata_text.split("\n\n", 1)
    assert "Description-Content-Type: " + expected_content_type in header.splitlines()
    assert body == expected_body


@pytest.mark.parametrize(
    ("readme_line", "expected_content_type"),
    [
        (
            'readme = {file = "README.md", content-type = "text/plain"}',
            "text/plain",
        ),
        (
            'readme = {file = "README.txt", content-type = "text/markdown"}',
            "text/markdown",
        ),
        (
            'readme = {file = "README.rst"}',
            "text/x-rst",
        ),
    ],
)
def test_readme_file_table_content_type(
    tmp_path: Path, readme_line: str, expected_content_type: str
) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [readme_line])
    filename = readme_line.split('file = "', 1)[1].split('"', 1)[0]
    write_files(root, {filename: "Readme body\n"})

    metadata = read_project_metadata(root, None)
    assert metadata.description == "Readme body\n"
    assert metadata.description_content_type == expected_content_type


def test_readme_body_trailing_newlines_normalized(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ['readme = "README.md"'])
    for content in (
        "No trailing newline",
        "One trailing newline\n",
        "Many trailing newlines\n\n\n",
    ):
        write_files(root, {"README.md": content})
        metadata_text = format_metadata(read_project_metadata(root, None))
        _, body = metadata_text.split("\n\n", 1)
        assert body == content.rstrip("\n") + "\n"
        assert not body.endswith("\n\n")


def test_no_readme_metadata_unchanged(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root)

    metadata = read_project_metadata(root, None)
    assert metadata.description is None
    assert metadata.description_content_type is None
    assert metadata.authors == []
    assert metadata.maintainers == []
    assert metadata.keywords == []
    assert metadata.urls == {}
    assert format_metadata(metadata) == (
        "Metadata-Version: 2.1\nName: demo\nVersion: 1.0.0\n"
    )


def test_metadata_without_readme_has_no_blank_body(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(
        root,
        [
            'keywords = ["demo"]',
            'authors = [{name = "Alice"}]',
        ],
        extra_tables='[project.urls]\nHomepage = "https://example.com"\n',
    )

    metadata_text = format_metadata(read_project_metadata(root, None))
    assert metadata_text.endswith("\n")
    assert not metadata_text.endswith("\n\n")
    assert "Description-Content-Type:" not in metadata_text


@pytest.mark.parametrize(
    "readme_line",
    ['readme = "README.md"', 'readme = {file = "README.md"}'],
)
def test_missing_readme_raises_clear_error(tmp_path: Path, readme_line: str) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [readme_line])

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    message = str(exc_info.value)
    assert "project.readme" in message
    assert "README.md" in message
    assert "missing" in message


def test_readme_directory_raises_clear_error(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ['readme = "README"'])
    (root / "README").mkdir()

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    message = str(exc_info.value)
    assert "project.readme" in message
    assert "README" in message
    assert "not a regular file" in message


def test_readme_non_utf8_raises_clear_error(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ['readme = "README.md"'])
    write_files(root, {"README.md": b"\xff\xfe\x00"})

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    message = str(exc_info.value)
    assert "project.readme" in message
    assert "README.md" in message
    assert "UTF-8" in message


def test_readme_escape_outside_project_root_is_rejected(tmp_path: Path) -> None:
    outside = tmp_path / "outside.md"
    outside.write_text("outside\n", encoding="utf-8")
    root = tmp_path / "project"
    write_pyproject(root, ['readme = "../outside.md"'])

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    message = str(exc_info.value)
    assert "project.readme" in message
    assert "outside the project root" in message


@pytest.mark.parametrize(
    ("project_line", "expected"),
    [
        ("readme = 123", "project.readme must be a file path string or a table"),
        (
            'readme = {file = "README.md", text = "both"}',
            "either 'file' or 'text', not both",
        ),
        ("readme = {}", "must specify 'file' or 'text'"),
        (
            'readme = {text = "ok", content-type = 123}',
            "content-type' must be a string",
        ),
        (
            'readme = {text = "ok", content-type = ""}',
            "content-type' must not be empty",
        ),
        ("readme = {file = 123}", "'file' must be a string"),
        ("readme = {text = 123}", "'text' must be a string"),
        ('readme = {text = "ok", charset = "utf-8"}', "unsupported key"),
    ],
)
def test_invalid_readme_shapes_raise_clear_error(
    tmp_path: Path, project_line: str, expected: str
) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [project_line])

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    assert expected in str(exc_info.value)


def test_authors_and_maintainers_contact_formats(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(
        root,
        [
            "authors = [",
            '  {name = "C. Schultz", email = "cschultz@example.com"},',
            '  {name = "Name Only"},',
            '  {email = "email@example.com"},',
            "]",
            "maintainers = [",
            '  {name = "Maintainer Only"},',
            '  {name = "Maint Name", email = "maint@example.com"},',
            "]",
        ],
    )
    metadata = read_project_metadata(root, None)
    lines = format_metadata(metadata).splitlines()
    assert [line for line in lines if line.startswith("Author")] == [
        'Author-email: "C. Schultz" <cschultz@example.com>',
        "Author: Name Only",
        "Author-email: email@example.com",
    ]
    assert [line for line in lines if line.startswith("Maintainer")] == [
        "Maintainer: Maintainer Only",
        "Maintainer-email: Maint Name <maint@example.com>",
    ]


@pytest.mark.parametrize(
    ("project_line", "expected"),
    [
        ('authors = "Alice"', "project.authors must be an array of tables"),
        (
            'authors = ["Alice <alice@example.com>"]',
            "project.authors entry 0 must be a table",
        ),
        ("authors = [{}]", "entry 0 must specify at least one of 'name' or 'email'"),
        ("authors = [{name = 123}]", "entry 0 'name' must be a string"),
        ("authors = [{email = 123}]", "entry 0 'email' must be a string"),
        (
            'authors = [{name = "Alice", email = "not-an-email"}]',
            "entry 0 has an invalid 'email' address",
        ),
        (
            'authors = [{name = "Doe, John", email = "john@example.com"}]',
            "must not contain commas",
        ),
        (
            'authors = [{name = "Alice", role = "lead"}]',
            "entry 0 has unsupported key(s): role",
        ),
        ('maintainers = "Bob"', "project.maintainers must be an array of tables"),
        (
            "maintainers = [{}]",
            "entry 0 must specify at least one of 'name' or 'email'",
        ),
    ],
)
def test_invalid_authors_and_maintainers_raise_clear_error(
    tmp_path: Path, project_line: str, expected: str
) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [project_line])

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    assert expected in str(exc_info.value)


def test_keywords_emitted_as_single_comma_separated_field(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ['keywords = ["zig", "python", "extension"]'])

    metadata = read_project_metadata(root, None)
    assert metadata.keywords == ["zig", "python", "extension"]
    lines = format_metadata(metadata).splitlines()
    assert [line for line in lines if line.startswith("Keywords:")] == [
        "Keywords: zig,python,extension"
    ]


def test_empty_keywords_omits_field(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ["keywords = []"])

    metadata_text = format_metadata(read_project_metadata(root, None))
    assert "Keywords:" not in metadata_text


@pytest.mark.parametrize(
    ("project_line", "expected"),
    [
        ('keywords = "zig"', "project.keywords must be an array of strings"),
        ('keywords = ["zig", 42]', "entry 1 must be a string"),
        ('keywords = ["zig", ""]', "entry 1 must not be empty"),
    ],
)
def test_invalid_keywords_raise_clear_error(
    tmp_path: Path, project_line: str, expected: str
) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [project_line])

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    assert expected in str(exc_info.value)


def test_project_urls_preserve_toml_order(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(
        root,
        extra_tables=(
            "[project.urls]\n"
            'Repository = "https://github.com/example/demo"\n'
            'Homepage = "https://example.com"\n'
            'Issues = "https://github.com/example/demo/issues"\n'
        ),
    )

    metadata = read_project_metadata(root, None)
    assert list(metadata.urls) == ["Repository", "Homepage", "Issues"]
    lines = format_metadata(metadata).splitlines()
    assert [line for line in lines if line.startswith("Project-URL:")] == [
        "Project-URL: Repository, https://github.com/example/demo",
        "Project-URL: Homepage, https://example.com",
        "Project-URL: Issues, https://github.com/example/demo/issues",
    ]


def test_empty_project_urls_omits_field(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ["urls = {}"])

    metadata = read_project_metadata(root, None)
    assert metadata.urls == {}
    assert "Project-URL:" not in format_metadata(metadata)


@pytest.mark.parametrize(
    ("extra_tables", "project_lines", "expected"),
    [
        ('urls = ["https://example.com"]', [], "project.urls must be a table"),
        ("", ["urls = {Homepage = 123}"], "project.urls['Homepage'] must be a string"),
        ("", ['urls = {Homepage = ""}'], "project.urls['Homepage'] must not be empty"),
        ("", ['urls = {"" = "https://example.com"}'], "labels must not be empty"),
    ],
)
def test_invalid_project_urls_raise_clear_error(
    tmp_path: Path,
    project_lines: list[str],
    extra_tables: str,
    expected: str,
) -> None:
    root = tmp_path / "project"
    write_pyproject(root, project_lines, extra_tables=extra_tables)

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    assert expected in str(exc_info.value)


def test_format_metadata_existing_license_contract(
    tmp_path: Path,
) -> None:
    root = tmp_path / "project"
    write_pyproject(
        root,
        [
            'description = "Demo"',
            'license = "MIT"',
            'license-files = ["LICENSE"]',
            'readme = {text = "Body"}',
        ],
    )
    write_files(root, {"LICENSE": "MIT\n"})

    metadata_text = format_metadata(read_project_metadata(root, None))
    header, body = metadata_text.split("\n\n", 1)
    lines = header.splitlines()
    assert lines[0] == "Metadata-Version: 2.4"
    assert "License-Expression: MIT" in lines
    assert "License-File: LICENSE" in lines
    assert "Description-Content-Type: text/plain" in lines
    assert body == "Body\n"


def test_manual_project_metadata_defaults_keep_metadata_2_1() -> None:
    metadata = ProjectMetadata(
        name="demo",
        version="1.0.0",
        summary=None,
        license=None,
        classifiers=[],
        requires_python=None,
        dependencies=[],
    )
    assert format_metadata(metadata) == (
        "Metadata-Version: 2.1\nName: demo\nVersion: 1.0.0\n"
    )
