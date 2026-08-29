library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

library STD;
use STD.ENV.ALL;

entity spi_to_uart_tb is
end entity spi_to_uart_tb;

architecture testbench of spi_to_uart_tb is

    constant c_CLK_PERIOD         : time := 10 ns;
    constant c_DATA_WIDTH         : positive := 8;
    constant c_START_BYTE         : std_logic_vector(7 downto 0) := x"7E";
    constant c_FRAME_BUFFER_WIDTH : positive := 2;

    signal r_clk                    : std_logic := '0';
    signal r_reset                  : std_logic := '0';
    signal r_spi_rx_frame_ready     : std_logic := '0';
    signal r_spi_rx_fifo_empty      : std_logic := '1';
    signal r_spi_rx_data            : std_logic_vector(c_DATA_WIDTH-1 downto 0) := (others => '0');
    signal r_uart_read_en           : std_logic := '0';
    signal r_clear_status           : std_logic := '0';

    signal w_spi_rx_read_en         : std_logic;
    signal w_uart_buffer_empty      : std_logic;
    signal w_uart_data              : std_logic_vector(c_DATA_WIDTH-1 downto 0);
    signal w_buffered_frame_count   : std_logic_vector(c_FRAME_BUFFER_WIDTH-1 downto 0);
    signal w_frame_buffer_overflow  : std_logic;
    signal w_rx_underflow           : std_logic;

begin

    r_clk <= not r_clk after c_CLK_PERIOD / 2;

    UUT : entity work.spi_to_uart
        generic map (
            c_DATA_WIDTH         => c_DATA_WIDTH,
            c_START_BYTE         => c_START_BYTE,
            c_FRAME_BUFFER_WIDTH => c_FRAME_BUFFER_WIDTH
        )
        port map (
            i_clk                          => r_clk,
            i_reset                        => r_reset,
            i_spi_rx_frame_ready           => r_spi_rx_frame_ready,
            i_spi_rx_fifo_empty            => r_spi_rx_fifo_empty,
            i_spi_rx_data                  => r_spi_rx_data,
            o_spi_rx_read_en               => w_spi_rx_read_en,
            i_uart_read_en                 => r_uart_read_en,
            o_uart_buffer_empty            => w_uart_buffer_empty,
            o_uart_data                    => w_uart_data,
            i_clear_status                 => r_clear_status,
            o_buffered_frame_count         => w_buffered_frame_count,
            o_frame_buffer_overflow_sticky => w_frame_buffer_overflow,
            o_rx_underflow_sticky          => w_rx_underflow
        );

    p_STIMULUS : process

        procedure p_WAIT_FOR_RISING_EDGE is
        begin
            wait until rising_edge(r_clk);
            wait for 1 ns;
        end procedure p_WAIT_FOR_RISING_EDGE;

        procedure p_EXPECT_FRAME_COUNT (
            constant c_expected : in natural;
            constant c_test     : in string
        ) is
        begin
            assert to_integer(unsigned(w_buffered_frame_count)) = c_expected
                report c_test & ": expected buffered frame count = " &
                       integer'image(c_expected) & ", observed = " &
                       integer'image(to_integer(unsigned(w_buffered_frame_count)))
                severity failure;
        end procedure p_EXPECT_FRAME_COUNT;

        procedure p_EXPECT_UART_EMPTY (
            constant c_expected : in std_logic;
            constant c_test     : in string
        ) is
        begin
            assert w_uart_buffer_empty = c_expected
                report c_test & ": expected o_uart_buffer_empty = " &
                       std_logic'image(c_expected) & ", observed = " &
                       std_logic'image(w_uart_buffer_empty)
                severity failure;
        end procedure p_EXPECT_UART_EMPTY;

        procedure p_EXPECT_READ_ENABLE (
            constant c_expected : in std_logic;
            constant c_test     : in string
        ) is
        begin
            assert w_spi_rx_read_en = c_expected
                report c_test & ": expected o_spi_rx_read_en = " &
                       std_logic'image(c_expected) & ", observed = " &
                       std_logic'image(w_spi_rx_read_en)
                severity failure;
        end procedure p_EXPECT_READ_ENABLE;

        procedure p_EXPECT_NO_DIAGNOSTICS (
            constant c_test : in string
        ) is
        begin
            assert w_frame_buffer_overflow = '0'
                report c_test & ": expected overflow sticky = '0', observed overflow sticky asserted"
                severity failure;

            assert w_rx_underflow = '0'
                report c_test & ": expected underflow sticky = '0', observed underflow sticky asserted"
                severity failure;
        end procedure p_EXPECT_NO_DIAGNOSTICS;

        procedure p_RESET_DUT (
            constant c_test : in string
        ) is
        begin
            report c_test & ": applying synchronous reset" severity note;

            r_spi_rx_frame_ready <= '0';
            r_uart_read_en       <= '0';
            r_clear_status       <= '0';
            r_spi_rx_fifo_empty  <= '1';
            r_spi_rx_data        <= (others => '0');
            r_reset              <= '1';

            p_WAIT_FOR_RISING_EDGE;

            p_EXPECT_FRAME_COUNT(0, c_test & " reset count check");
            p_EXPECT_UART_EMPTY('1', c_test & " reset UART empty check");
            p_EXPECT_READ_ENABLE('0', c_test & " reset read-enable check");

            assert w_frame_buffer_overflow = '0'
                report c_test & ": expected overflow sticky cleared by reset, observed '1'"
                severity failure;

            assert w_rx_underflow = '0'
                report c_test & ": expected underflow sticky cleared by reset, observed '1'"
                severity failure;

            r_reset <= '0';
            wait for 1 ns;
        end procedure p_RESET_DUT;

        procedure p_PULSE_FRAME_READY (
            constant c_expected_count : in natural;
            constant c_test           : in string
        ) is
        begin
            report c_test & ": pulsing i_spi_rx_frame_ready for one clock" severity note;

            r_spi_rx_frame_ready <= '1';
            p_WAIT_FOR_RISING_EDGE;
            r_spi_rx_frame_ready <= '0';
            wait for 1 ns;

            p_EXPECT_FRAME_COUNT(c_expected_count, c_test);
        end procedure p_PULSE_FRAME_READY;

        procedure p_PULSE_REJECTED_UART_READ (
            constant c_expected_count : in natural;
            constant c_test           : in string
        ) is
        begin
            report c_test & ": issuing a UART read request that must be rejected" severity note;

            r_uart_read_en <= '1';
            wait for 1 ns;
            p_EXPECT_READ_ENABLE('0', c_test & " pre-edge gating check");

            p_WAIT_FOR_RISING_EDGE;
            r_uart_read_en <= '0';
            wait for 1 ns;

            p_EXPECT_READ_ENABLE('0', c_test & " post-edge gating check");
            p_EXPECT_FRAME_COUNT(c_expected_count, c_test & " count preservation check");
        end procedure p_PULSE_REJECTED_UART_READ;

        procedure p_REQUEST_AND_RETURN_BYTE (
            constant c_byte                         : in std_logic_vector(c_DATA_WIDTH-1 downto 0);
            constant c_last_physical_byte           : in boolean;
            constant c_expected_count_before_decode : in natural;
            constant c_expected_count_after_decode  : in natural;
            constant c_require_no_underflow_after   : in boolean;
            constant c_test                         : in string
        ) is
        begin
            report c_test & ": requesting and returning byte 0x" & to_hstring(c_byte) severity note;

            r_uart_read_en <= '1';
            wait for 1 ns;

            p_EXPECT_UART_EMPTY('0', c_test & " UART availability check");
            p_EXPECT_READ_ENABLE('1', c_test & " accepted-read gating check");

            wait until rising_edge(r_clk);

            -- The synchronous FIFO produces the newly read byte immediately
            -- after this accepted read edge.  The DUT decodes it one edge later.
            r_uart_read_en <= '0';
            r_spi_rx_data  <= c_byte;

            if c_last_physical_byte then
                r_spi_rx_fifo_empty <= '1';
            else
                r_spi_rx_fifo_empty <= '0';
            end if;

            wait for 1 ns;

            p_EXPECT_READ_ENABLE('0', c_test & " one-clock request check");

            assert w_uart_data = c_byte
                report c_test & ": expected o_uart_data = 0x" & to_hstring(c_byte) &
                       " immediately after FIFO return, observed 0x" & to_hstring(w_uart_data)
                severity failure;

            p_EXPECT_FRAME_COUNT(c_expected_count_before_decode,
                                 c_test & " count before decoder observation");

            assert w_rx_underflow = '0'
                report c_test & ": underflow asserted while the accepted FIFO read was still pending decode"
                severity failure;

            if c_last_physical_byte then
                p_EXPECT_UART_EMPTY('1', c_test & " physical-empty exposure check");
            end if;

            p_WAIT_FOR_RISING_EDGE;

            assert w_uart_data = c_byte
                report c_test & ": expected o_uart_data to retain returned byte 0x" &
                       to_hstring(c_byte) & " through decoder edge, observed 0x" &
                       to_hstring(w_uart_data)
                severity failure;

            p_EXPECT_FRAME_COUNT(c_expected_count_after_decode,
                                 c_test & " count after decoder observation");

            if c_require_no_underflow_after then
                assert w_rx_underflow = '0'
                    report c_test & ": expected underflow sticky = '0' after valid decoder observation, observed '1'"
                    severity failure;
            end if;
        end procedure p_REQUEST_AND_RETURN_BYTE;

        procedure p_CLEAR_STATUS (
            constant c_expected_count : in natural;
            constant c_test           : in string
        ) is
        begin
            report c_test & ": pulsing i_clear_status for one clock" severity note;

            r_clear_status <= '1';
            p_WAIT_FOR_RISING_EDGE;
            r_clear_status <= '0';
            wait for 1 ns;

            assert w_frame_buffer_overflow = '0'
                report c_test & ": expected overflow sticky cleared, observed '1'"
                severity failure;

            assert w_rx_underflow = '0'
                report c_test & ": expected underflow sticky cleared, observed '1'"
                severity failure;

            p_EXPECT_FRAME_COUNT(c_expected_count,
                                 c_test & " frame count must not change when status is cleared");
        end procedure p_CLEAR_STATUS;

    begin

        ----------------------------------------------------------------------
        -- Test 1: Reset and initialization
        ----------------------------------------------------------------------
        report "TEST 1: Reset and initialization" severity note;
        p_RESET_DUT("TEST 1");

        r_spi_rx_data <= x"3C";
        wait for 1 ns;
        assert w_uart_data = x"3C"
            report "TEST 1 data mirror: expected o_uart_data = 0x3C, observed 0x" &
                   to_hstring(w_uart_data)
            severity failure;

        ----------------------------------------------------------------------
        -- Test 2: Physical FIFO data without a frame-ready token
        ----------------------------------------------------------------------
        report "TEST 2: Physical FIFO data without a frame-ready token" severity note;
        r_spi_rx_data       <= x"5A";
        r_spi_rx_fifo_empty <= '0';
        wait for 1 ns;

        p_EXPECT_FRAME_COUNT(0, "TEST 2 initial count");
        p_EXPECT_UART_EMPTY('1', "TEST 2 token gating");
        p_PULSE_REJECTED_UART_READ(0, "TEST 2 no-token read request");

        assert w_uart_data = x"5A"
            report "TEST 2 data pass-through: expected o_uart_data = 0x5A, observed 0x" &
                   to_hstring(w_uart_data)
            severity failure;

        ----------------------------------------------------------------------
        -- Test 3: One frame-ready token
        ----------------------------------------------------------------------
        report "TEST 3: One frame-ready token" severity note;
        p_PULSE_FRAME_READY(1, "TEST 3 frame-ready pulse");
        p_EXPECT_UART_EMPTY('0', "TEST 3 complete frame is available");
        p_EXPECT_READ_ENABLE('0', "TEST 3 no read without UART request");

        ----------------------------------------------------------------------
        -- Test 4: Read gating
        ----------------------------------------------------------------------
        report "TEST 4: Read gating combinations" severity note;
        report "TEST 4A: token = 0, FIFO nonempty, UART request = 1" severity note;
        p_RESET_DUT("TEST 4A");
        r_spi_rx_fifo_empty <= '0';
        wait for 1 ns;
        p_PULSE_REJECTED_UART_READ(0, "TEST 4A");

        report "TEST 4B: token > 0, FIFO empty, UART request = 1" severity note;
        p_RESET_DUT("TEST 4B");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 4B token creation");
        r_spi_rx_fifo_empty <= '1';
        wait for 1 ns;
        p_PULSE_REJECTED_UART_READ(1, "TEST 4B");

        report "TEST 4C: token > 0, FIFO nonempty, UART request = 0" severity note;
        p_RESET_DUT("TEST 4C");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 4C token creation");
        r_uart_read_en <= '0';
        wait for 1 ns;
        p_EXPECT_READ_ENABLE('0', "TEST 4C");

        report "TEST 4D: token > 0, FIFO nonempty, UART request = 1" severity note;
        p_REQUEST_AND_RETURN_BYTE(x"99", false, 1, 1, true,
                                  "TEST 4D valid gated read");
        p_EXPECT_NO_DIAGNOSTICS("TEST 4D");

        ----------------------------------------------------------------------
        -- Test 5: Complete one-byte-payload frame
        ----------------------------------------------------------------------
        report "TEST 5: Complete one-byte-payload frame 7E 01 A5" severity note;
        p_RESET_DUT("TEST 5");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 5 token creation");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true,
                                  "TEST 5 start byte");
        p_REQUEST_AND_RETURN_BYTE(x"01", false, 1, 1, true,
                                  "TEST 5 length byte");
        p_REQUEST_AND_RETURN_BYTE(x"A5", true, 1, 0, true,
                                  "TEST 5 final payload byte");

        p_EXPECT_UART_EMPTY('1', "TEST 5 completed frame empty check");
        p_EXPECT_NO_DIAGNOSTICS("TEST 5");
        p_WAIT_FOR_RISING_EDGE;
        p_EXPECT_NO_DIAGNOSTICS("TEST 5 post-completion stability");

        ----------------------------------------------------------------------
        -- Test 6: Multi-byte payload frame
        ----------------------------------------------------------------------
        report "TEST 6: Multi-byte payload frame 7E 04 11 22 33 44" severity note;
        p_RESET_DUT("TEST 6");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 6 token creation");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 6 byte 1 start");
        p_REQUEST_AND_RETURN_BYTE(x"04", false, 1, 1, true, "TEST 6 byte 2 length");
        p_REQUEST_AND_RETURN_BYTE(x"11", false, 1, 1, true, "TEST 6 payload 1");
        p_REQUEST_AND_RETURN_BYTE(x"22", false, 1, 1, true, "TEST 6 payload 2");
        p_REQUEST_AND_RETURN_BYTE(x"33", false, 1, 1, true, "TEST 6 payload 3");
        p_REQUEST_AND_RETURN_BYTE(x"44", true, 1, 0, true, "TEST 6 payload 4 final");

        p_EXPECT_UART_EMPTY('1', "TEST 6 completed frame empty check");
        p_EXPECT_NO_DIAGNOSTICS("TEST 6");

        ----------------------------------------------------------------------
        -- Test 7: Zero-length frame
        ----------------------------------------------------------------------
        report "TEST 7: Zero-length frame 7E 00" severity note;
        p_RESET_DUT("TEST 7");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 7 token creation");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 7 start byte");
        p_REQUEST_AND_RETURN_BYTE(x"00", true, 1, 0, true, "TEST 7 zero length byte");

        p_EXPECT_UART_EMPTY('1', "TEST 7 no payload required");
        p_EXPECT_NO_DIAGNOSTICS("TEST 7");

        ----------------------------------------------------------------------
        -- Test 8: Multiple queued frames
        ----------------------------------------------------------------------
        report "TEST 8: Multiple queued frames" severity note;
        p_RESET_DUT("TEST 8");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 8 first token");
        p_PULSE_FRAME_READY(2, "TEST 8 second token");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 2, 2, true, "TEST 8 frame 1 start");
        p_REQUEST_AND_RETURN_BYTE(x"01", false, 2, 2, true, "TEST 8 frame 1 length");
        p_REQUEST_AND_RETURN_BYTE(x"A1", false, 2, 1, true, "TEST 8 frame 1 final payload");

        p_EXPECT_UART_EMPTY('0', "TEST 8 second frame remains available");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 8 frame 2 start");
        p_REQUEST_AND_RETURN_BYTE(x"02", false, 1, 1, true, "TEST 8 frame 2 length");
        p_REQUEST_AND_RETURN_BYTE(x"B1", false, 1, 1, true, "TEST 8 frame 2 payload 1");
        p_REQUEST_AND_RETURN_BYTE(x"B2", true, 1, 0, true, "TEST 8 frame 2 payload 2 final");

        p_EXPECT_NO_DIAGNOSTICS("TEST 8");

        ----------------------------------------------------------------------
        -- Test 9: Frame arriving while another frame is being consumed
        ----------------------------------------------------------------------
        report "TEST 9: Frame arriving while another frame is being consumed" severity note;
        p_RESET_DUT("TEST 9");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 9 first token");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 9 active frame start");
        p_REQUEST_AND_RETURN_BYTE(x"02", false, 1, 1, true, "TEST 9 active frame length");

        report "TEST 9: accepting first payload read while a new frame-ready pulse arrives" severity note;
        r_uart_read_en       <= '1';
        r_spi_rx_frame_ready <= '1';
        wait for 1 ns;
        p_EXPECT_READ_ENABLE('1', "TEST 9 simultaneous read and token arrival gating");

        wait until rising_edge(r_clk);
        r_uart_read_en       <= '0';
        r_spi_rx_frame_ready <= '0';
        r_spi_rx_data        <= x"D1";
        r_spi_rx_fifo_empty  <= '0';
        wait for 1 ns;

        assert w_uart_data = x"D1"
            report "TEST 9 payload 1: expected o_uart_data = 0xD1, observed 0x" &
                   to_hstring(w_uart_data)
            severity failure;
        p_EXPECT_FRAME_COUNT(2, "TEST 9 count after new token arrival");
        assert w_rx_underflow = '0'
            report "TEST 9: underflow asserted while payload read was pending decode"
            severity failure;

        p_WAIT_FOR_RISING_EDGE;
        p_EXPECT_FRAME_COUNT(2, "TEST 9 active frame not complete after first payload");

        p_REQUEST_AND_RETURN_BYTE(x"D2", false, 2, 1, true,
                                  "TEST 9 active frame final payload");
        p_EXPECT_UART_EMPTY('0', "TEST 9 newly arrived frame remains buffered");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 9 new frame start");
        p_REQUEST_AND_RETURN_BYTE(x"00", true, 1, 0, true, "TEST 9 new zero-length frame");
        p_EXPECT_NO_DIAGNOSTICS("TEST 9");

        ----------------------------------------------------------------------
        -- Test 10: Simultaneous frame arrival and frame consumption
        ----------------------------------------------------------------------
        report "TEST 10: Simultaneous frame arrival and final-byte decode" severity note;
        p_RESET_DUT("TEST 10");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 10 initial token");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 10 frame 1 start");
        p_REQUEST_AND_RETURN_BYTE(x"01", false, 1, 1, true, "TEST 10 frame 1 length");

        report "TEST 10: accepting final payload byte before simultaneous decode/arrival edge" severity note;
        r_uart_read_en <= '1';
        wait for 1 ns;
        p_EXPECT_READ_ENABLE('1', "TEST 10 final read acceptance");

        wait until rising_edge(r_clk);
        r_uart_read_en      <= '0';
        r_spi_rx_data       <= x"E1";
        r_spi_rx_fifo_empty <= '0';
        wait for 1 ns;

        assert w_uart_data = x"E1"
            report "TEST 10 final payload return: expected o_uart_data = 0xE1, observed 0x" &
                   to_hstring(w_uart_data)
            severity failure;
        p_EXPECT_FRAME_COUNT(1, "TEST 10 count before final-byte decode");
        assert w_rx_underflow = '0'
            report "TEST 10: underflow asserted while final byte was pending decode"
            severity failure;

        r_spi_rx_frame_ready <= '1';
        p_WAIT_FOR_RISING_EDGE;
        r_spi_rx_frame_ready <= '0';
        wait for 1 ns;

        p_EXPECT_FRAME_COUNT(1, "TEST 10 simultaneous increment and decrement");
        p_EXPECT_NO_DIAGNOSTICS("TEST 10 simultaneous event diagnostics");
        assert w_uart_data = x"E1"
            report "TEST 10 simultaneous edge: expected o_uart_data = 0xE1, observed 0x" &
                   to_hstring(w_uart_data)
            severity failure;

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 10 frame 2 start");
        p_REQUEST_AND_RETURN_BYTE(x"00", true, 1, 0, true, "TEST 10 frame 2 zero length");

        ----------------------------------------------------------------------
        -- Test 11: Leading unexpected byte
        ----------------------------------------------------------------------
        report "TEST 11: Leading unexpected byte 55 7E 01 CC" severity note;
        p_RESET_DUT("TEST 11");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 11 token creation");

        p_REQUEST_AND_RETURN_BYTE(x"55", false, 1, 1, true, "TEST 11 unexpected leading byte");
        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 11 recognized start byte");
        p_REQUEST_AND_RETURN_BYTE(x"01", false, 1, 1, true, "TEST 11 length byte");
        p_REQUEST_AND_RETURN_BYTE(x"CC", true, 1, 0, true, "TEST 11 final payload byte");

        p_EXPECT_NO_DIAGNOSTICS("TEST 11");

        ----------------------------------------------------------------------
        -- Test 12: Underflow before any byte is available
        ----------------------------------------------------------------------
        report "TEST 12: Underflow before any byte is available" severity note;
        p_RESET_DUT("TEST 12");
        r_spi_rx_fifo_empty <= '1';
        p_PULSE_FRAME_READY(1, "TEST 12 token creation while FIFO empty");
        p_WAIT_FOR_RISING_EDGE;

        p_EXPECT_FRAME_COUNT(1, "TEST 12 token remains buffered");
        p_EXPECT_UART_EMPTY('1', "TEST 12 UART remains empty");
        assert w_rx_underflow = '1'
            report "TEST 12: expected underflow sticky = '1' after token existed with empty FIFO, observed '0'"
            severity failure;

        p_PULSE_REJECTED_UART_READ(1, "TEST 12 no read forwarded while FIFO empty");

        ----------------------------------------------------------------------
        -- Test 13: Underflow in the middle of a frame
        ----------------------------------------------------------------------
        report "TEST 13: Underflow in the middle of frame 7E 03 10" severity note;
        p_RESET_DUT("TEST 13");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 13 token creation");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 13 start byte");
        p_REQUEST_AND_RETURN_BYTE(x"03", false, 1, 1, true, "TEST 13 length byte");
        p_REQUEST_AND_RETURN_BYTE(x"10", true, 1, 1, false,
                                  "TEST 13 first payload and physical FIFO exhaustion");

        r_uart_read_en <= '1';
        wait for 1 ns;
        p_EXPECT_READ_ENABLE('0', "TEST 13 no read forwarded after physical FIFO empties");
        p_EXPECT_UART_EMPTY('1', "TEST 13 UART becomes empty while frame incomplete");

        p_WAIT_FOR_RISING_EDGE;
        r_uart_read_en <= '0';
        wait for 1 ns;

        p_EXPECT_FRAME_COUNT(1, "TEST 13 incomplete frame token retained");
        assert w_rx_underflow = '1'
            report "TEST 13: expected underflow sticky = '1' for incomplete frame with empty FIFO, observed '0'"
            severity failure;
        p_EXPECT_READ_ENABLE('0', "TEST 13 read remains suppressed");

        ----------------------------------------------------------------------
        -- Test 14: No false underflow on final pending read
        ----------------------------------------------------------------------
        report "TEST 14: No false underflow on final pending read" severity note;
        p_RESET_DUT("TEST 14");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 14 token creation");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 14 start byte");
        p_REQUEST_AND_RETURN_BYTE(x"01", false, 1, 1, true, "TEST 14 length byte");
        p_REQUEST_AND_RETURN_BYTE(x"FA", true, 1, 0, true,
                                  "TEST 14 final physical and logical payload byte");

        p_WAIT_FOR_RISING_EDGE;
        p_EXPECT_FRAME_COUNT(0, "TEST 14 stable completed count");
        assert w_rx_underflow = '0'
            report "TEST 14: false underflow asserted after valid final pending read completed"
            severity failure;

        ----------------------------------------------------------------------
        -- Test 15: Frame-counter overflow
        ----------------------------------------------------------------------
        report "TEST 15: Frame-counter saturation and overflow sticky" severity note;
        p_RESET_DUT("TEST 15");
        r_spi_rx_fifo_empty <= '0';

        p_PULSE_FRAME_READY(1, "TEST 15 pulse 1");
        p_PULSE_FRAME_READY(2, "TEST 15 pulse 2");
        p_PULSE_FRAME_READY(3, "TEST 15 pulse 3");
        p_PULSE_FRAME_READY(3, "TEST 15 pulse 4 at saturated count");

        p_EXPECT_FRAME_COUNT(3, "TEST 15 saturated count must remain three");
        assert w_frame_buffer_overflow = '1'
            report "TEST 15: expected overflow sticky = '1' on fourth token, observed '0'"
            severity failure;
        assert to_integer(unsigned(w_buffered_frame_count)) /= 0
            report "TEST 15: frame counter wrapped to zero instead of saturating at three"
            severity failure;

        ----------------------------------------------------------------------
        -- Test 16: Clear overflow sticky flag
        ----------------------------------------------------------------------
        report "TEST 16: Clear overflow sticky without changing count" severity note;
        r_spi_rx_frame_ready <= '0';
        r_spi_rx_fifo_empty  <= '0';
        wait for 1 ns;
        p_CLEAR_STATUS(3, "TEST 16");

        ----------------------------------------------------------------------
        -- Test 17: Clear underflow sticky flag
        ----------------------------------------------------------------------
        report "TEST 17: Clear underflow sticky without changing count" severity note;
        p_RESET_DUT("TEST 17");
        r_spi_rx_fifo_empty <= '1';
        p_PULSE_FRAME_READY(1, "TEST 17 create underflowing token");
        p_WAIT_FOR_RISING_EDGE;

        assert w_rx_underflow = '1'
            report "TEST 17 setup: expected underflow sticky = '1', observed '0'"
            severity failure;
        p_EXPECT_FRAME_COUNT(1, "TEST 17 setup count");

        r_spi_rx_fifo_empty <= '0';
        wait for 1 ns;
        p_CLEAR_STATUS(1, "TEST 17 clear after removing underflow condition");

        ----------------------------------------------------------------------
        -- Test 18: Reset during a partially consumed frame
        ----------------------------------------------------------------------
        report "TEST 18: Reset during a partially consumed frame" severity note;
        p_RESET_DUT("TEST 18 initial reset");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 18 token creation");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 18 partial frame start");
        p_REQUEST_AND_RETURN_BYTE(x"02", false, 1, 1, true, "TEST 18 partial frame length");
        p_EXPECT_FRAME_COUNT(1, "TEST 18 count before mid-frame reset");

        p_RESET_DUT("TEST 18 mid-frame reset");
        p_EXPECT_FRAME_COUNT(0, "TEST 18 reset removed partial token");
        p_EXPECT_UART_EMPTY('1', "TEST 18 reset hides FIFO");
        p_EXPECT_READ_ENABLE('0', "TEST 18 reset suppresses reads");
        p_EXPECT_NO_DIAGNOSTICS("TEST 18 reset diagnostics");

        report "TEST 18: verifying decoder restarts from start-byte search state" severity note;
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 18 new token after reset");
        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 18 new frame start");
        p_REQUEST_AND_RETURN_BYTE(x"01", false, 1, 1, true, "TEST 18 new frame length");
        p_REQUEST_AND_RETURN_BYTE(x"C7", true, 1, 0, true, "TEST 18 new frame payload");
        p_EXPECT_NO_DIAGNOSTICS("TEST 18 resumed operation");

        ----------------------------------------------------------------------
        -- Test 19: Reset with multiple buffered tokens
        ----------------------------------------------------------------------
        report "TEST 19: Reset with multiple buffered tokens" severity note;
        p_RESET_DUT("TEST 19 initial reset");
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 19 first token");
        p_PULSE_FRAME_READY(2, "TEST 19 second token");
        p_EXPECT_FRAME_COUNT(2, "TEST 19 count before reset");

        p_RESET_DUT("TEST 19 reset with multiple tokens");
        p_EXPECT_FRAME_COUNT(0, "TEST 19 no stale tokens after reset");
        p_EXPECT_UART_EMPTY('1', "TEST 19 UART empty after reset");

        ----------------------------------------------------------------------
        -- Test 20: Final clean transaction
        ----------------------------------------------------------------------
        report "TEST 20: Final clean transaction 7E 02 5A C3" severity note;
        r_spi_rx_fifo_empty <= '0';
        p_PULSE_FRAME_READY(1, "TEST 20 token creation");

        p_REQUEST_AND_RETURN_BYTE(x"7E", false, 1, 1, true, "TEST 20 start byte");
        p_REQUEST_AND_RETURN_BYTE(x"02", false, 1, 1, true, "TEST 20 length byte");
        p_REQUEST_AND_RETURN_BYTE(x"5A", false, 1, 1, true, "TEST 20 payload 1");
        p_REQUEST_AND_RETURN_BYTE(x"C3", true, 1, 0, true, "TEST 20 payload 2 final");

        p_EXPECT_UART_EMPTY('1', "TEST 20 final UART empty check");
        p_EXPECT_READ_ENABLE('0', "TEST 20 final read-enable check");
        p_EXPECT_NO_DIAGNOSTICS("TEST 20 final diagnostics");

        report "ALL SPI_TO_UART TESTS PASSED" severity note;
        finish;
        wait;

    end process p_STIMULUS;

end architecture testbench;
