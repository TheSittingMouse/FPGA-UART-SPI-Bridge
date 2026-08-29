
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use STD.ENV.ALL;


entity uart_to_spi_tb is
end uart_to_spi_tb;


architecture Behavioral of uart_to_spi_tb is

    constant c_DATA_WIDTH : positive := 8;
    constant c_START_BYTE : std_logic_vector(7 downto 0) := x"7E";
    constant c_MAX_FRAME_LENGTH : natural := 4;
    constant c_START_BUFFER_WIDTH : positive := 2;
    constant c_WAIT_BUSY_TIMEOUT_CYCLES : positive := 4;

    constant c_CLK_PERIOD : time := 10 ns;

    constant c_START_PULSE_TIMEOUT_CYCLES : positive := 12;

    subtype t_BYTE is std_logic_vector(c_DATA_WIDTH-1 downto 0);

    signal r_CLK : std_logic := '0';
    signal r_RESET : std_logic := '0';

    signal r_UART_WRITE_EN : std_logic := '0';
    signal r_UART_DATA : t_BYTE := (others => '0');
    signal w_UART_BUFFER_FULL : std_logic := '0';

    signal w_SPI_CMD_WRITE_EN : std_logic := '0';
    signal w_SPI_CMD_DATA : t_BYTE := (others => '0');
    signal r_SPI_CMD_FIFO_FULL : std_logic := '0';

    signal w_SPI_START_TRANSACTION : std_logic := '0';
    signal r_SPI_BUSY : std_logic := '0';

    signal r_CLEAR_STATUS : std_logic := '0';
    signal w_BUFFERED_START_COUNT : std_logic_vector(c_START_BUFFER_WIDTH-1 downto 0) := (others => '0');
    signal w_START_BUFFER_OVERFLOW_STICKY : std_logic := '0';
    signal w_WAIT_BUSY_TIMEOUT_STICKY : std_logic := '0';

begin

    p_CLK : process
    begin
        r_CLK <= '0';
        wait for c_CLK_PERIOD / 2;
        r_CLK <= '1';
        wait for c_CLK_PERIOD / 2;
    end process p_CLK;


    UUT : entity work.uart_to_spi
    generic map (
        c_DATA_WIDTH => c_DATA_WIDTH,
        c_START_BYTE => c_START_BYTE,
        c_MAX_FRAME_LENGTH => c_MAX_FRAME_LENGTH,
        c_START_BUFFER_WIDTH => c_START_BUFFER_WIDTH,
        c_WAIT_BUSY_TIMEOUT_CYCLES => c_WAIT_BUSY_TIMEOUT_CYCLES
    )
    port map (
        i_clk => r_CLK,
        i_reset => r_RESET,

        i_uart_write_en => r_UART_WRITE_EN,
        i_uart_data => r_UART_DATA,
        o_uart_buffer_full => w_UART_BUFFER_FULL,

        o_spi_cmd_write_en => w_SPI_CMD_WRITE_EN,
        o_spi_cmd_data => w_SPI_CMD_DATA,
        i_spi_cmd_fifo_full => r_SPI_CMD_FIFO_FULL,

        o_spi_start_transaction => w_SPI_START_TRANSACTION,
        i_spi_busy => r_SPI_BUSY,

        i_clear_status => r_CLEAR_STATUS,
        o_buffered_start_count => w_BUFFERED_START_COUNT,
        o_start_buffer_overflow_sticky => w_START_BUFFER_OVERFLOW_STICKY,
        o_wait_busy_timeout_sticky => w_WAIT_BUSY_TIMEOUT_STICKY
    );


    p_TEST_BENCH : process is

        procedure p_tick_n(constant n : positive) is
        begin
            for i in 1 to n loop
                wait until rising_edge(r_CLK);
                wait for 1 ns;
            end loop;
        end procedure p_tick_n;


        procedure p_RESET_DUT is
        begin
            r_UART_WRITE_EN <= '0';
            r_UART_DATA <= (others => '0');
            r_SPI_CMD_FIFO_FULL <= '0';
            r_SPI_BUSY <= '0';
            r_CLEAR_STATUS <= '0';

            r_RESET <= '1';
            p_tick_n(2);
            r_RESET <= '0';
            p_tick_n(1);

            assert w_SPI_CMD_WRITE_EN = '0'
                report "Reset: SPI command write enable should be low."
                severity failure;

            assert w_SPI_START_TRANSACTION = '0'
                report "Reset: SPI start transaction should be low."
                severity failure;

            assert unsigned(w_BUFFERED_START_COUNT) = to_unsigned(0, c_START_BUFFER_WIDTH)
                report "Reset: buffered start count should be zero."
                severity failure;

            assert w_START_BUFFER_OVERFLOW_STICKY = '0'
                report "Reset: start-buffer overflow flag should be low."
                severity failure;

            assert w_WAIT_BUSY_TIMEOUT_STICKY = '0'
                report "Reset: wait-busy timeout flag should be low."
                severity failure;
        end procedure p_RESET_DUT;


        procedure p_ASSERT_BUFFERED_COUNT(constant expected_count : natural;
                                          constant test_name : string) is
        begin
            assert unsigned(w_BUFFERED_START_COUNT) = to_unsigned(expected_count, c_START_BUFFER_WIDTH)
                report test_name & ": unexpected buffered start count."
                severity failure;
        end procedure p_ASSERT_BUFFERED_COUNT;


        procedure p_ASSERT_NO_START_FOR(constant n : positive;
                                        constant test_name : string) is
        begin
            for i in 1 to n loop
                p_tick_n(1);

                assert w_SPI_START_TRANSACTION = '0'
                    report test_name & ": unexpected SPI start pulse."
                    severity failure;
            end loop;
        end procedure p_ASSERT_NO_START_FOR;


        procedure p_SEND_UART_BYTE(constant data_to_send : t_BYTE;
                                   constant expected_forward : boolean;
                                   constant test_name : string) is
        begin
            wait until falling_edge(r_CLK);

            r_UART_DATA <= data_to_send;
            r_UART_WRITE_EN <= '1';
            wait for 1 ns;

            assert w_SPI_CMD_DATA = data_to_send
                report test_name & ": SPI command data does not match the UART byte."
                severity failure;

            if expected_forward then
                assert w_SPI_CMD_WRITE_EN = '1'
                    report test_name & ": expected UART byte was not forwarded to the SPI command FIFO."
                    severity failure;
            else
                assert w_SPI_CMD_WRITE_EN = '0'
                    report test_name & ": UART byte was forwarded although it should have been ignored or discarded."
                    severity failure;
            end if;

            wait until rising_edge(r_CLK);
            wait for 1 ns;

            r_UART_WRITE_EN <= '0';
            wait for 1 ns;

            assert w_SPI_CMD_WRITE_EN = '0'
                report test_name & ": SPI command write enable remained high after the UART write pulse."
                severity failure;
        end procedure p_SEND_UART_BYTE;


        procedure p_WAIT_FOR_START_PULSE(constant test_name : string) is
            variable v_found : boolean := false;
        begin
            for i in 1 to c_START_PULSE_TIMEOUT_CYCLES loop
                p_tick_n(1);

                if w_SPI_START_TRANSACTION = '1' then
                    v_found := true;
                    exit;
                end if;
            end loop;

            assert v_found
                report test_name & ": SPI start pulse was not produced."
                severity failure;
        end procedure p_WAIT_FOR_START_PULSE;


        procedure p_ACKNOWLEDGE_START(constant expected_count_after : natural;
                                      constant test_name : string) is
        begin
            assert w_SPI_START_TRANSACTION = '1'
                report test_name & ": p_ACKNOWLEDGE_START was called without an active start pulse."
                severity failure;

            r_SPI_BUSY <= '1';
            p_tick_n(1);

            assert w_SPI_START_TRANSACTION = '0'
                report test_name & ": SPI start should be a one-clock pulse."
                severity failure;

            p_ASSERT_BUFFERED_COUNT(expected_count_after, test_name);
        end procedure p_ACKNOWLEDGE_START;


        procedure p_FINISH_SPI_TRANSACTION(constant test_name : string) is
        begin
            assert r_SPI_BUSY = '1'
                report test_name & ": SPI busy should be high before finishing the transaction."
                severity failure;

            r_SPI_BUSY <= '0';
            p_tick_n(1);

            assert w_SPI_START_TRANSACTION = '0'
                report test_name & ": a new SPI start was asserted before the scheduler returned to idle."
                severity failure;
        end procedure p_FINISH_SPI_TRANSACTION;


        procedure p_CLEAR_DIAGNOSTICS(constant test_name : string) is
        begin
            wait until falling_edge(r_CLK);
            r_CLEAR_STATUS <= '1';
            wait until rising_edge(r_CLK);
            wait for 1 ns;
            r_CLEAR_STATUS <= '0';

            assert w_START_BUFFER_OVERFLOW_STICKY = '0'
                report test_name & ": start-buffer overflow sticky flag did not clear."
                severity failure;

            assert w_WAIT_BUSY_TIMEOUT_STICKY = '0'
                report test_name & ": wait-busy timeout sticky flag did not clear."
                severity failure;
        end procedure p_CLEAR_DIAGNOSTICS;


        procedure p_SEND_ZERO_LENGTH_FRAME(constant expected_forward : boolean;
                                           constant test_name : string) is
        begin
            p_SEND_UART_BYTE(c_START_BYTE, expected_forward, test_name & " start byte");
            p_SEND_UART_BYTE(x"00", expected_forward, test_name & " length byte");
        end procedure p_SEND_ZERO_LENGTH_FRAME;


        procedure p_TEST_INITIALIZATION is
        begin
            report "TEST: INITIALIZATION / IDLE";
            p_RESET_DUT;

            assert w_UART_BUFFER_FULL = '0'
                report "Initialization: UART buffer-full output should be low."
                severity failure;

            p_ASSERT_NO_START_FOR(3, "Initialization");
            report "SUCCESS";
        end procedure p_TEST_INITIALIZATION;


        procedure p_TEST_IGNORE_BYTES_BEFORE_START is
        begin
            report "TEST: IGNORE BYTES BEFORE START BYTE";
            p_RESET_DUT;

            p_SEND_UART_BYTE(x"00", false, "Garbage byte 0x00");
            p_SEND_UART_BYTE(x"55", false, "Garbage byte 0x55");
            p_SEND_UART_BYTE(x"7D", false, "Garbage byte 0x7D");

            p_ASSERT_BUFFERED_COUNT(0, "Garbage-byte test");
            p_ASSERT_NO_START_FOR(3, "Garbage-byte test");
            report "SUCCESS";
        end procedure p_TEST_IGNORE_BYTES_BEFORE_START;


        procedure p_TEST_VALID_FRAME_AND_START_HANDSHAKE is
        begin
            report "TEST: VALID FRAME FORWARDING AND START HANDSHAKE";
            p_RESET_DUT;

            p_SEND_UART_BYTE(c_START_BYTE, true, "Valid frame start");
            p_SEND_UART_BYTE(x"03", true, "Valid frame length");
            p_SEND_UART_BYTE(x"11", true, "Valid frame payload 0");
            p_SEND_UART_BYTE(x"22", true, "Valid frame payload 1");
            p_SEND_UART_BYTE(x"33", true, "Valid frame payload 2");

            p_ASSERT_BUFFERED_COUNT(1, "Valid frame completion");
            p_WAIT_FOR_START_PULSE("Valid frame start scheduling");
            p_ACKNOWLEDGE_START(0, "Valid frame start acknowledgment");

            p_ASSERT_NO_START_FOR(3, "Valid frame while SPI busy");
            p_FINISH_SPI_TRANSACTION("Valid frame completion");
            p_ASSERT_NO_START_FOR(3, "Valid frame after SPI completion");

            report "SUCCESS";
        end procedure p_TEST_VALID_FRAME_AND_START_HANDSHAKE;


        procedure p_TEST_FRAMES_BUFFERED_DURING_SPI_TRANSACTION is
        begin
            report "TEST: BUFFER FRAMES WHILE SPI TRANSACTION IS ACTIVE";
            p_RESET_DUT;

            -- Launch the first transaction normally.
            p_SEND_ZERO_LENGTH_FRAME(true, "Active transaction frame A");
            p_WAIT_FOR_START_PULSE("Active transaction frame A");
            p_ACKNOWLEDGE_START(0, "Active transaction frame A");

            -- The scheduler is now in WAIT_COMPLETE while SPI remains busy.
            p_SEND_ZERO_LENGTH_FRAME(true, "Buffered frame B");
            p_SEND_UART_BYTE(c_START_BYTE, true, "Buffered frame C start");
            p_SEND_UART_BYTE(x"01", true, "Buffered frame C length");
            p_SEND_UART_BYTE(x"C1", true, "Buffered frame C payload");

            p_ASSERT_BUFFERED_COUNT(2, "Frames buffered during SPI busy");
            p_ASSERT_NO_START_FOR(3, "Frames buffered during SPI busy");

            -- Complete frame A, then consume B and C in order.
            p_FINISH_SPI_TRANSACTION("Complete frame A");

            p_WAIT_FOR_START_PULSE("Start buffered frame B");
            p_ACKNOWLEDGE_START(1, "Acknowledge buffered frame B");
            p_ASSERT_NO_START_FOR(2, "Buffered frame B active");
            p_FINISH_SPI_TRANSACTION("Complete buffered frame B");

            p_WAIT_FOR_START_PULSE("Start buffered frame C");
            p_ACKNOWLEDGE_START(0, "Acknowledge buffered frame C");
            p_ASSERT_NO_START_FOR(2, "Buffered frame C active");
            p_FINISH_SPI_TRANSACTION("Complete buffered frame C");
            p_ASSERT_NO_START_FOR(2, "All buffered frames consumed");

            report "SUCCESS";
        end procedure p_TEST_FRAMES_BUFFERED_DURING_SPI_TRANSACTION;


        procedure p_TEST_SIMULTANEOUS_FRAME_COMPLETE_AND_START_ACCEPT is
        begin
            report "TEST: SIMULTANEOUS FRAME COMPLETION AND START ACCEPTANCE";
            p_RESET_DUT;

            -- Keep SPI externally busy while frame A is accumulated.
            r_SPI_BUSY <= '1';
            p_SEND_ZERO_LENGTH_FRAME(true, "Simultaneous-event frame A");
            p_ASSERT_BUFFERED_COUNT(1, "Simultaneous-event frame A");

            -- Begin frame B, but hold its final payload byte.
            p_SEND_UART_BYTE(c_START_BYTE, true, "Simultaneous-event frame B start");
            p_SEND_UART_BYTE(x"01", true, "Simultaneous-event frame B length");

            -- Permit the scheduler to issue frame A's start request.
            r_SPI_BUSY <= '0';
            p_WAIT_FOR_START_PULSE("Simultaneous-event frame A start");

            -- On the next rising edge, SPI accepts frame A at the same time
            -- that the decoder completes frame B.
            r_SPI_BUSY <= '1';
            r_UART_DATA <= x"B1";
            r_UART_WRITE_EN <= '1';
            wait for 1 ns;

            assert w_SPI_CMD_WRITE_EN = '1'
                report "Simultaneous-event frame B payload was not forwarded."
                severity failure;

            assert w_SPI_CMD_DATA = x"B1"
                report "Simultaneous-event frame B payload data mismatch."
                severity failure;

            wait until rising_edge(r_CLK);
            wait for 1 ns;
            r_UART_WRITE_EN <= '0';
            wait for 1 ns;

            assert w_SPI_START_TRANSACTION = '0'
                report "Simultaneous event: SPI start pulse should end after one clock."
                severity failure;

            -- One token was consumed and one was added on the same edge.
            p_ASSERT_BUFFERED_COUNT(1, "Simultaneous enqueue/dequeue");

            p_FINISH_SPI_TRANSACTION("Complete simultaneous-event frame A");
            p_WAIT_FOR_START_PULSE("Start simultaneous-event frame B");
            p_ACKNOWLEDGE_START(0, "Acknowledge simultaneous-event frame B");
            p_FINISH_SPI_TRANSACTION("Complete simultaneous-event frame B");

            report "SUCCESS";
        end procedure p_TEST_SIMULTANEOUS_FRAME_COMPLETE_AND_START_ACCEPT;


        procedure p_TEST_COMMAND_FIFO_BACKPRESSURE is
        begin
            report "TEST: SPI COMMAND FIFO BACKPRESSURE";
            p_RESET_DUT;
            r_SPI_BUSY <= '1';

            -- A full FIFO prevents the start byte from being accepted.
            r_SPI_CMD_FIFO_FULL <= '1';
            wait for 1 ns;

            assert w_UART_BUFFER_FULL = '1'
                report "FIFO backpressure: UART buffer-full should follow SPI FIFO full while waiting for a frame."
                severity failure;

            p_SEND_UART_BYTE(c_START_BYTE, false, "Blocked frame start");
            p_ASSERT_BUFFERED_COUNT(0, "Blocked frame start");

            -- Retry the same byte after space becomes available.
            r_SPI_CMD_FIFO_FULL <= '0';
            wait for 1 ns;
            p_SEND_UART_BYTE(c_START_BYTE, true, "Retried frame start");
            p_SEND_UART_BYTE(x"02", true, "Backpressure frame length");

            -- Stall one payload byte. It must not advance the payload counter.
            r_SPI_CMD_FIFO_FULL <= '1';
            wait for 1 ns;

            assert w_UART_BUFFER_FULL = '1'
                report "FIFO backpressure: UART buffer-full should be high during payload reception."
                severity failure;

            p_SEND_UART_BYTE(x"A1", false, "Blocked payload byte");
            p_ASSERT_BUFFERED_COUNT(0, "Blocked payload byte");

            r_SPI_CMD_FIFO_FULL <= '0';
            wait for 1 ns;
            p_SEND_UART_BYTE(x"A1", true, "Retried payload byte");
            p_SEND_UART_BYTE(x"A2", true, "Final payload byte");

            p_ASSERT_BUFFERED_COUNT(1, "Backpressure frame completion");
            assert w_UART_BUFFER_FULL = '0'
                report "FIFO backpressure: UART buffer-full should clear after the SPI FIFO is no longer full."
                severity failure;

            report "SUCCESS";
        end procedure p_TEST_COMMAND_FIFO_BACKPRESSURE;


        procedure p_TEST_MAXIMUM_VALID_LENGTH is
        begin
            report "TEST: MAXIMUM VALID FRAME LENGTH";
            p_RESET_DUT;
            r_SPI_BUSY <= '1';

            p_SEND_UART_BYTE(c_START_BYTE, true, "Maximum-length frame start");
            p_SEND_UART_BYTE(x"04", true, "Maximum-length frame length");
            p_SEND_UART_BYTE(x"01", true, "Maximum-length payload 0");
            p_SEND_UART_BYTE(c_START_BYTE, true, "Maximum-length payload contains start byte");
            p_SEND_UART_BYTE(x"03", true, "Maximum-length payload 2");
            p_SEND_UART_BYTE(x"04", true, "Maximum-length payload 3");

            p_ASSERT_BUFFERED_COUNT(1, "Maximum-length frame completion");
            p_ASSERT_NO_START_FOR(2, "Maximum-length frame while SPI busy");

            report "SUCCESS";
        end procedure p_TEST_MAXIMUM_VALID_LENGTH;


        procedure p_TEST_ZERO_LENGTH_FRAME is
        begin
            report "TEST: ZERO-LENGTH FRAME IS FORWARDED AND SCHEDULED";
            p_RESET_DUT;
            r_SPI_BUSY <= '1';

            p_SEND_ZERO_LENGTH_FRAME(true, "Zero-length frame");
            p_ASSERT_BUFFERED_COUNT(1, "Zero-length frame");
            p_ASSERT_NO_START_FOR(2, "Zero-length frame while SPI busy");

            r_SPI_BUSY <= '0';
            p_WAIT_FOR_START_PULSE("Zero-length frame start");
            p_ACKNOWLEDGE_START(0, "Zero-length frame acknowledgment");
            p_FINISH_SPI_TRANSACTION("Zero-length frame completion");

            report "SUCCESS";
        end procedure p_TEST_ZERO_LENGTH_FRAME;


        procedure p_TEST_OVERSIZED_FRAME_DISCARD is
        begin
            report "TEST: OVERSIZED FRAME HEADER FORWARDED, PAYLOAD DISCARDED";
            p_RESET_DUT;
            r_SPI_BUSY <= '1';

            p_SEND_UART_BYTE(c_START_BYTE, true, "Oversized frame start");
            p_SEND_UART_BYTE(x"05", true, "Oversized frame length");

            -- The header is treated as a complete command so the SPI engine can
            -- consume it and report the invalid length.
            p_ASSERT_BUFFERED_COUNT(1, "Oversized frame header");

            p_SEND_UART_BYTE(x"10", false, "Oversized payload 0");
            p_SEND_UART_BYTE(c_START_BYTE, false, "Oversized payload contains start byte");
            p_SEND_UART_BYTE(x"12", false, "Oversized payload 2");
            p_SEND_UART_BYTE(x"13", false, "Oversized payload 3");
            p_SEND_UART_BYTE(x"14", false, "Oversized payload 4");

            -- The decoder should be synchronized again after all five bytes.
            p_SEND_UART_BYTE(c_START_BYTE, true, "Post-oversize valid frame start");
            p_SEND_UART_BYTE(x"01", true, "Post-oversize valid frame length");
            p_SEND_UART_BYTE(x"5A", true, "Post-oversize valid frame payload");

            p_ASSERT_BUFFERED_COUNT(2, "Post-oversize valid frame");

            assert w_START_BUFFER_OVERFLOW_STICKY = '0'
                report "Oversized frame should not set the start-buffer overflow flag."
                severity failure;

            report "SUCCESS";
        end procedure p_TEST_OVERSIZED_FRAME_DISCARD;


        procedure p_TEST_START_BUFFER_OVERFLOW is
        begin
            report "TEST: BUFFERED START COUNTER OVERFLOW AND FRAME DISCARD";
            p_RESET_DUT;
            r_SPI_BUSY <= '1';

            -- A two-bit diagnostic counter can hold three pending starts.
            p_SEND_ZERO_LENGTH_FRAME(true, "Overflow fill frame 0");
            p_SEND_ZERO_LENGTH_FRAME(true, "Overflow fill frame 1");
            p_SEND_ZERO_LENGTH_FRAME(true, "Overflow fill frame 2");
            p_ASSERT_BUFFERED_COUNT(3, "Filled start buffer");

            assert w_START_BUFFER_OVERFLOW_STICKY = '0'
                report "Overflow flag asserted before the start buffer was exceeded."
                severity failure;

            -- The rejected frame must be consumed and discarded in full. The
            -- payload deliberately contains another start byte.
            p_SEND_UART_BYTE(c_START_BYTE, false, "Rejected overflow frame start");

            assert w_START_BUFFER_OVERFLOW_STICKY = '1'
                report "Rejected frame did not set the start-buffer overflow flag."
                severity failure;

            p_SEND_UART_BYTE(x"02", false, "Rejected overflow frame length");
            p_SEND_UART_BYTE(c_START_BYTE, false, "Rejected overflow payload start-like byte");
            p_SEND_UART_BYTE(x"44", false, "Rejected overflow payload final byte");

            p_ASSERT_BUFFERED_COUNT(3, "Overflow frame discard");

            -- Clearing diagnostics must not alter the queued transaction count.
            p_CLEAR_DIAGNOSTICS("Overflow diagnostic clear");
            p_ASSERT_BUFFERED_COUNT(3, "Overflow diagnostic clear");

            -- Free one slot and prove that the frame decoder resynchronized.
            r_SPI_BUSY <= '0';
            p_WAIT_FOR_START_PULSE("Drain one frame after overflow");
            p_ACKNOWLEDGE_START(2, "Drain one frame after overflow");
            p_FINISH_SPI_TRANSACTION("Complete drained frame after overflow");

            r_SPI_BUSY <= '1';
            p_SEND_ZERO_LENGTH_FRAME(true, "Valid frame after overflow discard");
            p_ASSERT_BUFFERED_COUNT(3, "Valid frame after overflow discard");

            report "SUCCESS";
        end procedure p_TEST_START_BUFFER_OVERFLOW;


        procedure p_TEST_WAIT_BUSY_TIMEOUT_AND_RETRY is
        begin
            report "TEST: WAIT_BUSY TIMEOUT, STICKY FLAG, AND RETRY";
            p_RESET_DUT;

            p_SEND_ZERO_LENGTH_FRAME(true, "Timeout frame");
            p_ASSERT_BUFFERED_COUNT(1, "Timeout frame queued");
            p_WAIT_FOR_START_PULSE("Initial timeout-frame start");

            -- Do not raise SPI busy. The start pulse must end after one clock,
            -- then WAIT_BUSY must time out without consuming the token.
            p_tick_n(1);

            assert w_SPI_START_TRANSACTION = '0'
                report "Timeout test: SPI start pulse lasted longer than one clock."
                severity failure;

            p_tick_n(c_WAIT_BUSY_TIMEOUT_CYCLES-1);

            assert w_WAIT_BUSY_TIMEOUT_STICKY = '1'
                report "Timeout test: WAIT_BUSY timeout flag was not asserted."
                severity failure;

            p_ASSERT_BUFFERED_COUNT(1, "Timeout should retain start token");

            -- The scheduler should return to IDLE and retry the same token.
            p_WAIT_FOR_START_PULSE("Retry after WAIT_BUSY timeout");
            p_ACKNOWLEDGE_START(0, "Retry acknowledgment");
            p_FINISH_SPI_TRANSACTION("Retry transaction completion");

            assert w_WAIT_BUSY_TIMEOUT_STICKY = '1'
                report "Timeout test: sticky timeout flag cleared without i_clear_status."
                severity failure;

            p_CLEAR_DIAGNOSTICS("Timeout diagnostic clear");
            p_ASSERT_BUFFERED_COUNT(0, "Timeout diagnostic clear");

            report "SUCCESS";
        end procedure p_TEST_WAIT_BUSY_TIMEOUT_AND_RETRY;


        procedure p_TEST_RESET_MID_FRAME is
        begin
            report "TEST: RESET DURING PARTIAL UART FRAME";
            p_RESET_DUT;
            r_SPI_BUSY <= '1';

            p_SEND_UART_BYTE(c_START_BYTE, true, "Partial frame start");
            p_SEND_UART_BYTE(x"03", true, "Partial frame length");
            p_SEND_UART_BYTE(x"A0", true, "Partial frame payload 0");

            -- Reset must forget the incomplete frame and all scheduler state.
            r_RESET <= '1';
            p_tick_n(2);
            r_RESET <= '0';
            p_tick_n(1);

            p_ASSERT_BUFFERED_COUNT(0, "Reset during partial frame");

            -- Remaining payload bytes are now garbage and must not be forwarded.
            p_SEND_UART_BYTE(x"A1", false, "Stale payload after reset 1");
            p_SEND_UART_BYTE(x"A2", false, "Stale payload after reset 2");

            p_SEND_ZERO_LENGTH_FRAME(true, "Valid frame after partial-frame reset");
            p_ASSERT_BUFFERED_COUNT(1, "Valid frame after partial-frame reset");

            report "SUCCESS";
        end procedure p_TEST_RESET_MID_FRAME;

    begin
        p_TEST_INITIALIZATION;
        p_TEST_IGNORE_BYTES_BEFORE_START;
        p_TEST_VALID_FRAME_AND_START_HANDSHAKE;
        p_TEST_FRAMES_BUFFERED_DURING_SPI_TRANSACTION;
        p_TEST_SIMULTANEOUS_FRAME_COMPLETE_AND_START_ACCEPT;
        p_TEST_COMMAND_FIFO_BACKPRESSURE;
        p_TEST_MAXIMUM_VALID_LENGTH;
        p_TEST_ZERO_LENGTH_FRAME;
        p_TEST_OVERSIZED_FRAME_DISCARD;
        p_TEST_START_BUFFER_OVERFLOW;
        p_TEST_WAIT_BUSY_TIMEOUT_AND_RETRY;
        p_TEST_RESET_MID_FRAME;

        report "ALL TESTS PASSED";
        finish;
        wait;
    end process p_TEST_BENCH;

end Behavioral;
