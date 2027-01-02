import signal
import sys

import click

from . import RecordsError, source, workspace
from .deploy import deploy as deploy_records
from .vault import Vault


@click.group(context_settings={"help_option_names": ["-h", "--help"]})
def cli() -> None:
    """Manage encrypted dotfile records."""


@cli.command()
@click.argument("path", required=False)
def unpack(path: str | None) -> None:
    """Materialize records or decrypt a protected workspace."""
    if path is None:
        source.unpack(Vault())
    else:
        workspace.unpack(Vault(), path)


@cli.command()
@click.argument("path", required=False)
def pack(path: str | None) -> None:
    """Re-encrypt materialized records or a protected workspace."""
    if path is None:
        source.pack(Vault())
    else:
        workspace.pack(Vault(), path)


@cli.command()
@click.argument("path", required=False)
def check(path: str | None) -> None:
    """Validate the vault, records, or a protected workspace."""
    vault = Vault()
    items = workspace.read_workspace(vault, path) if path else source.check(vault)
    print(f"validated {len(items)} records")


@cli.command()
@click.argument("path", required=False)
def edit(path: str | None) -> None:
    """Materialize and edit the source tree or one record."""
    source.edit_source(Vault(), path)


@cli.command()
@click.argument("collection", default="")
@click.argument("index", default="")
def workspace_edit(collection: str, index: str) -> None:
    """Edit a protected workspace, collection or record."""
    workspace.edit_workspace(Vault(), collection, index)


@cli.command()
def layout() -> None:
    """Show target-to-source mappings and attributes."""
    source.layout(Vault())


@cli.command()
@click.option("--directory", metavar="PATH")
def deploy(directory: str | None) -> None:
    """Decrypt records into protected runtime files for Hjem."""
    deploy_records(Vault(), directory)


def main() -> None:
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    signal.signal(signal.SIGHUP, signal.default_int_handler)
    args = sys.argv[1:]
    if not args or args[0] == "help":
        args = [*args[1:], "--help"]
    try:
        cli.main(args, standalone_mode=False)
    except click.ClickException as error:
        error.show()
        sys.exit(error.exit_code)
    except RecordsError as error:
        sys.exit(f"records: error: {error}")
    except OSError as error:
        sys.exit(f"records: error: {error.strerror or 'file operation failed'}")
    except ValueError, RecursionError:
        sys.exit("records: error: invalid records data")
    except click.Abort, KeyboardInterrupt:
        sys.exit(130)
