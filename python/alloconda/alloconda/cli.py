import click

from . import __version__
from . import cli_output as out
from .cli_build import build
from .cli_cache import cache
from .cli_ci import generate_ci
from .cli_develop import develop
from .cli_init import init, new
from .cli_inspect import inspect, inspect_lib
from .cli_publish import publish
from .cli_python import python
from .cli_sdist import sdist
from .cli_wheel import wheel
from .cli_wheel_all import wheel_all


@click.group()
@click.version_option(__version__, prog_name="alloconda")
@click.option(
    "-v",
    "--verbose",
    is_flag=True,
    help="Enable verbose output with detailed debugging information",
)
def main(verbose: bool) -> None:
    """\b
      ▜ ▜          ▌
    ▀▌▐ ▐ ▛▌▛▘▛▌▛▌▛▌▀▌
    █▌▐▖▐▖▙▌▙▖▙▌▌▌▙▌█▌

    Alloconda CLI for Zig-based Python extensions.
    """
    out.set_verbose(verbose)


main.add_command(build)
main.add_command(cache)
main.add_command(develop)
main.add_command(generate_ci)
main.add_command(init)
main.add_command(inspect)
main.add_command(inspect_lib)
main.add_command(new)
main.add_command(publish)
main.add_command(python)
main.add_command(sdist)
main.add_command(wheel)
main.add_command(wheel_all)


if __name__ == "__main__":
    main()
