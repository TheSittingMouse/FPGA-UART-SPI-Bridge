# Basys3 Top-Level Integration

`basys3_uart_spi_bridge_top.vhd` is the board wrapper for the bridge. It connects the Basys3 100 MHz clock, USB-UART interface, buttons, switches, LEDs, and Pmod JB to the reusable bridge RTL.

## Add the design to Vivado

1. Create an RTL project for the Basys3 board (or select its device manually).
2. Add the VHDL source files from `rtl/extern`, `rtl/design`, and this directory. The top-level file depends on the external and design entities, so compile them before `basys3_uart_spi_bridge_top.vhd` if your flow needs an explicit order.
3. Add `constrs/basys3_master.xdc` as a constraints file. It already enables the ports used by this wrapper and declares `i_clk` as a 10 ns clock.
4. Set `basys3_uart_spi_bridge_top` as the synthesis top, run synthesis and implementation, then generate the bitstream.

The XDC identifies itself as a Basys3 rev B template. Confirm the board revision, connected Pmod, I/O voltage requirements, and selected part in your Vivado project before programming hardware.

## Physical connections

| Top-level port | Basys3 connection in `constrs/basys3_master.xdc` | Use |
| -------------- | ------------------------------------------------ | --- |
| `i_clk` | W5 | 100 MHz oscillator |
| `i_btn_c` | U18 | Reset button (BTNC) |
| `i_btn_u` | T18 | Clear-status button (BTNU) |
| `i_sw[0]` | V17 | LED diagnostic-page selector |
| `o_led[15:0]` | Basys3 LEDs | Status display |
| `i_uart_rx` | B18 | USB-UART receive into FPGA |
| `o_uart_tx` | A18 | USB-UART transmit from FPGA |
| `o_spi_sck` | JB1 / A14 | SPI clock |
| `o_spi_ss` | JB2 / A16 | Active-low SPI slave select |
| `o_spi_mosi` | JB3 / B15 | SPI MOSI |
| `i_spi_miso` | JB4 / B16 | SPI MISO |

Connect the SPI peripheral's ground to a Basys3 Pmod ground and make sure its I/O signaling is compatible with the XDC's `LVCMOS33` standard. The provided constraint file maps only the active Pmod pins; power and ground are physical connections rather than top-level ports.

## Default operation

The default configuration uses 9,600 baud UART and a 1 MHz SPI clock in CPOL=1, CPHA=1 mode. Send a UART command frame as:

```text
7E <length> <payload byte 0> ... <payload byte N-1>
```

`length` must be from 1 to 255 for a transaction to execute. For example, `7E 03 11 22 33` sends three SPI payload bytes. The bridge sends a UART response frame beginning with `7E`, followed by the same length and the bytes sampled from MISO during that SPI transfer.

For a convenient manual host terminal, install `pyserial` and run the helper from the repository root with the top-level baud rate:

```text
python scripts/hex_serial_terminal.py --port COM5 --baud 9600
```

At its prompt, enter the full command frame such as `7e 03 11 22 33`; it sends those raw bytes and prints the raw response as hexadecimal. The script's own default is 115200 baud, so pass `--baud 9600` unless the VHDL `c_UART_BAUD` generic has been changed. See `scripts/README.md` for timeout and receive-buffer options.

Hold BTNC long enough for the configured debouncer to recognize it to reset the design. Press BTNU to clear sticky diagnostics without resetting the FIFOs or controller state.

## LED pages

`SW0 = 0` is the normal status page:

| LEDs | Meaning |
| ---- | ------- |
| `LED[3:0]` | Buffered UART-to-SPI transaction count (low four bits) |
| `LED[7:4]` | Buffered SPI-to-UART response-frame count (low four bits) |
| `LED[8]` | SPI busy |
| `LED[9:12]` | Command-FIFO full/empty and response-FIFO full/empty |
| `LED[13:15]` | Done, response-frame-ready, and controller-error sticky flags |

`SW0 = 1` is the diagnostic page:

| LEDs | Meaning |
| ---- | ------- |
| `LED[3:0]` | Sticky controller error code |
| `LED[4:9]` | Controller error, SPI RX overrun, UART-to-SPI overflow/timeout, and SPI-to-UART overflow/underflow sticky flags |
| `LED[10]` | UART receiver backpressure/full |
| `LED[11:14]` | Live done, error, response-frame-ready, and SPI-start pulses |
| `LED[15]` | Clear-status pulse |

Only `SW0` has a defined function in this top level. The remaining switch bits are constrained at the board level but are not consumed by the VHDL wrapper.

## Configuration checks

Before changing generics, preserve the RTL assertions: `c_DATA_WIDTH` must remain 8; `c_MAX_FRAME_LENGTH` must be 1 through 255 in the controller and transaction engine; each FIFO depth must be at least `c_MAX_FRAME_LENGTH + 2`; and the input clock frequency must divide the SPI frequency exactly with an even quotient. If you change `c_CLK_FREQ`, adjust the XDC clock constraint to match the real input clock.
