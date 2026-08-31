#!/usr/bin/env python3
"""
Simple raw-hex serial terminal.

Example:
    python hex_serial_terminal.py --port COM5 --baud 115200

Input:
    command-1 >> 7e 04 1c 5a a9 32

The text above is converted to these six raw bytes:
    0x7E 0x04 0x1C 0x5A 0xA9 0x32

No ASCII newline, carriage return, or other terminator is appended.
"""

from __future__ import annotations

import argparse
import sys
import time

try:
    import serial
except ImportError:
    print(
        "pyserial is not installed.\n"
        "Install it with:\n"
        "    python -m pip install pyserial",
        file=sys.stderr,
    )
    raise SystemExit(1)


def parse_hex_input(text: str) -> bytes:
    """
    Convert text such as '7e 04 1c 5a a9 32' into raw bytes.

    Commas are also accepted:
        '7e, 04, 1c, 5a, a9, 32'
    """
    cleaned = text.replace(",", " ").strip()

    if not cleaned:
        raise ValueError("no bytes entered")

    try:
        return bytes.fromhex(cleaned)
    except ValueError as exc:
        raise ValueError(
            "invalid hex input; enter complete byte pairs such as "
            "'7e 04 1c 5a a9 32'"
        ) from exc


def format_hex(data: bytes) -> str:
    """Format bytes as lower-case, space-separated hexadecimal."""
    return data.hex(" ")


def read_response(
    port: serial.Serial,
    first_byte_timeout: float,
    idle_timeout: float,
    maximum_timeout: float,
) -> bytes:
    """
    Read one binary response.

    Reading stops when:
      1. no first byte arrives within first_byte_timeout;
      2. bytes have arrived, then the line remains quiet for idle_timeout; or
      3. maximum_timeout is reached.

    This is useful for binary protocols that do not end responses with '\\n'.
    """
    response = bytearray()
    start_time = time.monotonic()
    first_byte_deadline = start_time + first_byte_timeout
    maximum_deadline = start_time + maximum_timeout
    last_byte_time: float | None = None

    while True:
        now = time.monotonic()

        if now >= maximum_deadline:
            break

        if not response and now >= first_byte_deadline:
            break

        if response and last_byte_time is not None:
            if now - last_byte_time >= idle_timeout:
                break

        bytes_waiting = port.in_waiting
        chunk = port.read(bytes_waiting if bytes_waiting > 0 else 1)

        if chunk:
            response.extend(chunk)
            last_byte_time = time.monotonic()

    return bytes(response)


def build_argument_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Send entered hexadecimal values as raw bytes over a serial port."
    )
    parser.add_argument(
        "--port",
        required=True,
        help="Serial port, for example COM5 or /dev/ttyUSB0.",
    )
    parser.add_argument(
        "--baud",
        type=int,
        default=115200,
        help="UART baud rate. Default: 115200.",
    )
    parser.add_argument(
        "--first-byte-timeout",
        type=float,
        default=1.0,
        help="Seconds to wait for the first response byte. Default: 1.0.",
    )
    parser.add_argument(
        "--idle-timeout",
        type=float,
        default=0.050,
        help=(
            "Finish a response after this many quiet seconds following the "
            "last received byte. Default: 0.050."
        ),
    )
    parser.add_argument(
        "--maximum-timeout",
        type=float,
        default=5.0,
        help="Maximum seconds spent collecting one response. Default: 5.0.",
    )
    parser.add_argument(
        "--keep-old-rx",
        action="store_true",
        help=(
            "Do not discard bytes already waiting in the RX buffer before "
            "sending each command."
        ),
    )
    return parser


def validate_arguments(args: argparse.Namespace) -> None:
    if args.baud <= 0:
        raise ValueError("baud rate must be greater than zero")

    if args.first_byte_timeout < 0:
        raise ValueError("first-byte timeout cannot be negative")

    if args.idle_timeout <= 0:
        raise ValueError("idle timeout must be greater than zero")

    if args.maximum_timeout <= 0:
        raise ValueError("maximum timeout must be greater than zero")

    if args.maximum_timeout < args.first_byte_timeout:
        raise ValueError(
            "maximum timeout must be greater than or equal to first-byte timeout"
        )


def main() -> int:
    parser = build_argument_parser()
    args = parser.parse_args()

    try:
        validate_arguments(args)
    except ValueError as exc:
        parser.error(str(exc))

    try:
        uart = serial.Serial(
            port=args.port,
            baudrate=args.baud,
            bytesize=serial.EIGHTBITS,
            parity=serial.PARITY_NONE,
            stopbits=serial.STOPBITS_ONE,
            timeout=min(0.010, args.idle_timeout),
            write_timeout=1.0,
            xonxoff=False,
            rtscts=False,
            dsrdtr=False,
        )
    except serial.SerialException as exc:
        print(f"Could not open {args.port}: {exc}", file=sys.stderr)
        return 1

    command_id = 1

    print(f"Connected to {args.port} at {args.baud} baud, 8-N-1.")
    print("Enter raw hex bytes. Type 'quit' or press Ctrl+C to exit.")
    print()

    try:
        while True:
            try:
                entered = input(f"command-{command_id} >> ").strip()
            except EOFError:
                print()
                break

            if entered.lower() in {"quit", "exit", "/quit", "/exit"}:
                break

            if not entered:
                continue

            try:
                payload = parse_hex_input(entered)
            except ValueError as exc:
                print(f"input error >> {exc}")
                continue

            try:
                if not args.keep_old_rx:
                    uart.reset_input_buffer()

                written = uart.write(payload)
                uart.flush()

                if written != len(payload):
                    print(
                        f"send error >> wrote {written} of {len(payload)} bytes"
                    )
                    continue

                response = read_response(
                    port=uart,
                    first_byte_timeout=args.first_byte_timeout,
                    idle_timeout=args.idle_timeout,
                    maximum_timeout=args.maximum_timeout,
                )
            except serial.SerialTimeoutException:
                print("send error >> serial write timed out")
                continue
            except serial.SerialException as exc:
                print(f"serial error >> {exc}", file=sys.stderr)
                return 1

            if response:
                print(f"response  >> {format_hex(response)}")
            else:
                print("response  >> <no response>")

            command_id += 1

    except KeyboardInterrupt:
        print("\nExiting.")
    finally:
        uart.close()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
