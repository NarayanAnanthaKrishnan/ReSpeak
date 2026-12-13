"""Local ReSpeak command-line entry point."""

import argparse

from engine import diagnostics


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="ReSpeak environment diagnostics CLI.")
    commands = parser.add_subparsers(dest="command")
    doctor = commands.add_parser("doctor", help="Report local tools and hardware.")
    diagnostics.add_arguments(doctor)

    args = parser.parse_args(argv)
    if args.command == "doctor":
        return diagnostics.main(args.profile)

    parser.print_help()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
