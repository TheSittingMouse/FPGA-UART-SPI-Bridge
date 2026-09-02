# UART-SPI Bridge for Basys3

I present a VHDL design bridges framed UART traffic to an SPI master and returns the resulting SPI response frames over UART. `basys3_uart_spi_bridge_top` integrates UART receiver/transmitter blocks, the two bridge directions, an SPI controller, debounced buttons, diagnostic LEDs, and the Basys3 pinout.

The design targets a 100 MHz Basys3 clock by default and uses standard IEEE VHDL libraries. Its modular structure also allows `uart_to_spi`, `spi_to_uart`, and `spi_controller` to be integrated separately in another FPGA design.

## Overview

On the UART-to-SPI path, the receiver accepts 8-bit UART characters and `uart_to_spi` searches for frames encoded as `START`, `LENGTH`, and `LENGTH` payload bytes. The default start byte is `0x7E`, which can be configured to be anything else. Complete accepted frames are written into the SPI controller command FIFO and represented by a buffered transaction-start token. The scheduler issues a one-clock `o_spi_start_transaction` pulse when the controller is idle; the controller then sends the payload bytes over SPI.

The transaction engine writes a response frame to its RX FIFO: the configured start byte, the transmitted length, and the bytes sampled from MISO. Once all expected SPI bytes arrive, it pulses `o_rx_frame_ready`. `spi_to_uart` counts those complete-frame notifications and permits the UART transmitter to read the response FIFO only while at least one complete response frame is buffered. UART output therefore follows the same `START | LENGTH | payload` structure.

For hardware interaction, `scripts/hex_serial_terminal.py` is an interactive Python serial terminal. It sends the hex bytes entered by the user without adding text terminators and prints the raw hexadecimal response. Enter the complete UART frame yourself, including `7E` and its length byte; the script does not construct or validate bridge frames (for now at least).

## Interface

The main synthesizable entity is `basys3_uart_spi_bridge_top` in `rtl/top/basys3_uart_spi_bridge_top.vhd`.

### Generics

| Generic / Parameter | Default | Description |
| ------------------- | ------- | ----------- |
| `c_DATA_WIDTH` | `8` | Data-path width in bits. The top level asserts that it is 8. |
| `c_CLK_FREQ` | `100_000_000` | Input clock frequency in hertz. |
| `c_UART_BAUD` | `9600` | UART bit rate in baud. |
| `c_START_BYTE` | `x"7E"` | Frame delimiter byte for both directions. |
| `c_MAX_FRAME_LENGTH` | `255` | Maximum nonzero payload length accepted by the SPI controller, in bytes. |
| `c_START_BUFFER_WIDTH` | `4` | Width in bits of the buffered UART-to-SPI start-token counter. |
| `c_WAIT_BUSY_TIMEOUT_CYCLES` | `15` | Clock cycles the UART-to-SPI scheduler waits for `i_spi_busy` after issuing a start pulse. |
| `c_FRAME_BUFFER_WIDTH` | `8` | Width in bits of the buffered SPI-to-UART complete-frame counter. |
| `c_SPI_FREQ` | `1_000_000` | SPI serial-clock frequency in hertz. |
| `c_SPI_CPOL` | `'1'` | SPI clock polarity. |
| `c_SPI_CPHA` | `'1'` | SPI clock phase. |
| `c_ENABLE_TIMEOUT` | `true` | Enables transaction-engine waits for SPI handshakes to time out. |
| `c_TIMEOUT_CYCLES` | `100_000` | Timeout threshold in input-clock cycles when enabled. |
| `c_TX_FIFO_DEPTH` | `512` | Command FIFO capacity in bytes; must be at least `c_MAX_FRAME_LENGTH + 2`. |
| `c_RX_FIFO_DEPTH` | `512` | Response FIFO capacity in bytes; must be at least `c_MAX_FRAME_LENGTH + 2`. |
| `c_DEBOUNCE_CYCLES` | `1_000_000` | Stable-sample count used by each button debouncer. |

### Ports

| Port | Direction | Description |
| ---- | --------- | ----------- |
| `i_clk` | `in` | System clock; the supplied XDC constrains it to 100 MHz. |
| `i_btn_c` | `in` | Raw Basys3 center-button input. Its debounced level is the active-high synchronous global reset. |
| `i_btn_u` | `in` | Raw Basys3 up-button input. Its debounced rising-edge pulse clears sticky status flags only. |
| `i_sw` | `in` | 16 Basys3 switches. `i_sw(0)` selects the LED diagnostic page; the other switch bits are unused by this top level. |
| `o_led` | `out` | 16 diagnostic LEDs, driven combinationally from live and sticky status. |
| `i_uart_rx` | `in` | UART receive line from the USB-UART interface. The receiver expects one start bit, eight data bits, and one stop bit. |
| `o_uart_tx` | `out` | UART transmit line carrying SPI response FIFO bytes. Idle level is high. |
| `o_spi_sck` | `out` | SPI serial clock. |
| `o_spi_ss` | `out` | Active-low SPI slave-select. |
| `o_spi_mosi` | `out` | SPI master-out/slave-in data. |
| `i_spi_miso` | `in` | SPI master-in/slave-out data sampled by the SPI master. |

## Implementation Details

`uart_to_spi` in `rtl/design/uart_to_spi.vhd` has a frame decoder (`c_FRAME_WAIT_START`, `c_FRAME_WAIT_LENGTH`, `c_FRAME_RECEIVE_PAYLOAD`, and `c_FRAME_DISCARD_PAYLOAD`) and an independent transaction scheduler. Bytes before `c_START_BYTE` are ignored. Valid frame bytes pass directly to the SPI command FIFO rather than being buffered again. If the scheduler's start-token counter is full, it consumes and discards the rejected frame so its payload cannot be reinterpreted as a later header. An oversized length header is forwarded, then its payload is discarded; the transaction engine subsequently reports invalid length. FIFO-full backpressure is passed to `rx_frame_reader` while bytes are being forwarded.

The scheduler emits a single-cycle start request when a buffered complete frame exists and `i_spi_busy` is low. It waits for `i_spi_busy` to acknowledge the request, decrements the token count on acknowledgement, and waits for the controller to return idle before considering the next frame. A missing acknowledgement after `c_WAIT_BUSY_TIMEOUT_CYCLES` sets `o_wait_busy_timeout_sticky` and retries later.

`spi_controller` in `rtl/extern/spi_controller.vhd` combines separate synchronous `fifo_queue` command and response FIFOs, `spi_transaction_engine`, and `spi_master`. It edge-detects `i_start_transaction` and ignores an edge while its engine or master is busy. Its sticky status registers record completion, response-frame readiness, engine error code, and master receive overrun; `i_clear_status` clears only those diagnostic registers.

`spi_transaction_engine` validates the command header and reads exactly the declared nonzero payload length. Before launching SPI bytes, it writes the response `START` and `LENGTH` to the response FIFO. It pipelines payload requests into the two-byte capacity exposed by `spi_master`, acknowledges received bytes only after storing them in the response FIFO, and finishes after the expected response byte count is stored. Error codes are `0x1` input underflow, `0x2` invalid length, `0x3` RX FIFO full at transaction start, `0x4` RX overflow, `0x5` SPI transmit/receive timeout, and `0x6` unexpected state.

`spi_to_uart` in `rtl/design/spi_to_uart.vhd` does not add another byte FIFO. It exposes the controller's response FIFO to `tx_frame_writer` only when its saturated complete-frame counter is nonzero and the physical FIFO is nonempty. Its delayed `r_read_pending` aligns the synchronous FIFO's registered output with the transmitter. It decrements the counter after decoding the full `START | LENGTH | payload` frame, and records frame-token overflow or a response-FIFO underflow as sticky diagnostics.

At the Basys3 top level, `button_debouncer` synchronizes and debounces the two buttons. `BTNC` produces the reset level; `BTNU` produces the clear-status pulse. With `i_sw(0) = '0'`, `o_led` displays the low four bits of the two bridge counters, controller/FIFO status, and completion/error sticky flags. With `i_sw(0) = '1'`, it displays error code, overflow/underflow flags, UART backpressure, and live event pulses.

## Implementation Results

Measured results depend on the selected FPGA device, Vivado version, constraints, and generic values.

### Setup

| Item | Value |
| ---- | ----- |
| Vivado Version | Vivado v2025.2 (64-bit) |
| Board constraints | `constrs/basys3_master.xdc` |
| Clock constraint | 10.00 ns period on `i_clk` |
| Important default configuration | 100 MHz clock, 9,600 baud, 1 MHz SPI, CPOL=1, CPHA=1 |
| Report type | Post-Implementation |

### Timing

| Metric | Value |
| ------ | ----- |
| Worst Negative Slack (WNS) | `3.475 ns` |
| Worst Hold Slack (WHS) | `0.060 ns` |
| Worst Pulse Width Slack (WPWS) | `3.750 ns` |

### Utilization

| Resource | Used |
| -------- | ---- |
| LUT | `453` |
| LUTRAM | `96` |
| FF | `300` |
| IO | `33` |

## Verification

`tb/uart_to_spi_tb.vhd` and `tb/spi_to_uart_tb.vhd` are behavioral, self-checking VHDL testbenches. Both use assertions with `severity failure`; their stimulus processes print an all-tests-passed note and call `finish` only after the checks complete. No simulator command files, post-synthesis tests, post-implementation tests, or recorded simulation results are included.

`scripts/hex_serial_terminal.py` is a host-side manual hardware test utility, not a simulation testbench. It requires Python and `pyserial`; see `scripts/README.md` for its command-line options and receive-timeout behavior.

`tb/uart_to_spi_tb.vhd` checks:

- Reset/idle state and ignoring bytes before the start byte; it verifies no command write or transaction start is produced.
- Valid framing, maximum valid length, and zero-length header handling; it checks command-byte forwarding, start scheduling, and token counts.
- Buffered frames while SPI is active and simultaneous frame completion/start acknowledgement; it checks ordering and one-clock start pulses.
- Command-FIFO backpressure; it checks that UART backpressure follows the FIFO-full input while forwarding.
- Oversized-frame payload discard and start-token counter saturation; it checks discard behavior and `o_start_buffer_overflow_sticky`.
- Busy-acknowledgement timeout, sticky-status clearing, and reset in a partial frame; it checks retry behavior and reset recovery.

`tb/spi_to_uart_tb.vhd` checks:

- Reset, data mirror behavior, frame-ready token gating, and all UART-read gating combinations.
- One-byte, multi-byte, zero-length, and sequential response-frame decoding; it checks read forwarding, frame counts, and empty indication.
- Simultaneous frame arrival/consumption and final-byte decode; it checks counter stability and absence of false underflow.
- Unexpected leading bytes, FIFO underflow before or during a frame, and no false underflow on a final pending read.
- Frame-counter saturation, sticky-flag clearing, and reset with partial or multiple buffered frames.

The testbenches instantiate only `uart_to_spi` and `spi_to_uart`; the integrated top level, `spi_controller`, UART serial blocks, SPI master, and physical pins are not exercised by the included testbenches.

## Waveforms

Coming in the near future.

## Notes / Limitations

- The RTL asserts `c_DATA_WIDTH = 8`; it is byte-oriented despite the exposed width generics.
- SPI transactions require a payload length from 1 through 255. A zero-length UART-to-SPI header can be queued, but `spi_transaction_engine` rejects it with error code `0x2`.
- UART RX provides only FIFO-full backpressure internally. There are no external UART flow-control pins, so a sender must tolerate the receiver's behavior when the downstream command FIFO is full.
- `fifo_queue` has a registered read output; the bridge state machines include explicit settle/capture cycles for this timing.
- `spi_master` requires `c_MAIN_CLK_FREQ` to be divisible by `c_SPI_FREQ` and their quotient to be even. Its receive path exposes a one-byte ready/valid handoff and reports an overrun diagnostic.
- The code comments in `rtl/extern/spi_master.vhd` identify an unresolved final-cycle RX-buffer-full case; treat that condition as unverified.
- Reset and status clear are driven only by debounced board buttons in the supplied top level. `BTNC` is level-sensitive after debouncing, while `BTNU` creates a one-clock clear pulse.
- The provided `constrs/basys3_master.xdc` maps only the ports used by this top-level file, it must be included in the Vivado project and the top-level entity selected explicitly.
