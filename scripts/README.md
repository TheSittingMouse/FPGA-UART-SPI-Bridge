# Hex Serial Terminal

`hex_serial_terminal.py` is a small interactive host utility for manual UART testing of the bridge. It converts space- or comma-separated hexadecimal byte pairs into raw serial bytes, sends them without adding a newline or other terminator, then prints the received bytes in hexadecimal.

It does not add the UART-SPI frame header or validate the length field. Enter the complete bridge command yourself, for example `7e 03 11 22 33` for a `0x7E` frame with three payload bytes.

## Setup and use

Install the only Python dependency:

```text
python -m pip install pyserial
```

Run the terminal from the repository root. Match `--baud` to the FPGA's `c_UART_BAUD` generic; the supplied top level defaults to 9600 baud, while the script defaults to 115200.

```text
python scripts/hex_serial_terminal.py --port COM5 --baud 9600
```

Enter hex bytes at the prompt. Commas and spaces are both accepted. Type `quit`, `exit`, `/quit`, or `/exit` to close the port and leave the program.

## Receive behavior

Before each send, the script discards already-buffered received bytes by default. Pass `--keep-old-rx` to retain them. It stops collecting a response when no first byte arrives before `--first-byte-timeout` (default 1 second), the line is quiet for `--idle-timeout` after received data (default 0.050 seconds), or `--maximum-timeout` expires (default 5 seconds). Use the command-line help to view all options:

```text
python scripts/hex_serial_terminal.py --help
```
