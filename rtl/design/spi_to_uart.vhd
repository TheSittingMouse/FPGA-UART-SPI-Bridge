library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;


entity spi_to_uart is
    Generic (
        constant c_DATA_WIDTH : positive := 8;
        constant c_START_BYTE : std_logic_vector(7 downto 0) := x"7E";
        constant c_FRAME_BUFFER_WIDTH : positive := 8
    );
    Port (
        ----------------------
        -- Clock / Reset
        i_clk : in std_logic;
        i_reset : in std_logic;
        ----------------------

        ----------------------
        -- SPI Controller Response FIFO Interface
        i_spi_rx_frame_ready : in std_logic;
        i_spi_rx_fifo_empty : in std_logic;
        i_spi_rx_data : in std_logic_vector(c_DATA_WIDTH-1 downto 0);

        o_spi_rx_read_en : out std_logic;
        ----------------------

        ----------------------
        -- UART Transmitter Buffer Interface
        i_uart_read_en : in std_logic;

        o_uart_buffer_empty : out std_logic;
        o_uart_data : out std_logic_vector(c_DATA_WIDTH-1 downto 0);
        ----------------------

        ----------------------
        -- Sticky Diagnostic Status
        -- i_clear_status clears only the sticky diagnostic flags.
        i_clear_status : in std_logic;
        o_buffered_frame_count : out std_logic_vector(c_FRAME_BUFFER_WIDTH-1 downto 0);
        o_frame_buffer_overflow_sticky : out std_logic;
        o_rx_underflow_sticky : out std_logic
        ----------------------
    );
end spi_to_uart;


architecture Behavioral of spi_to_uart is

    ----------------------
    -- Frame decoder states
    signal r_frame_state : std_logic_vector(1 downto 0) := "00";

    constant c_FRAME_WAIT_START : std_logic_vector(1 downto 0) := "00";
    constant c_FRAME_WAIT_LENGTH : std_logic_vector(1 downto 0) := "01";
    constant c_FRAME_RECEIVE_PAYLOAD : std_logic_vector(1 downto 0) := "10";
    ----------------------

    ----------------------
    -- Frame decoder registers
    signal r_frame_length : natural range 0 to 255 := 0;
    signal r_payload_count : natural range 0 to 255 := 0;
    signal r_read_pending : std_logic := '0';
    ----------------------

    ----------------------
    -- Completed frame token counter
    signal r_buffered_frame_count : unsigned(c_FRAME_BUFFER_WIDTH-1 downto 0) := (others => '0');

    constant c_FRAME_BUFFER_MAX : unsigned(c_FRAME_BUFFER_WIDTH-1 downto 0) := (others => '1');
    ----------------------

    ----------------------
    -- Sticky diagnostic registers
    signal r_frame_buffer_overflow_sticky : std_logic := '0';
    signal r_rx_underflow_sticky : std_logic := '0';
    ----------------------

    ----------------------
    -- Internal wires
    signal w_spi_rx_read_en : std_logic := '0';
    ----------------------

begin

    assert c_DATA_WIDTH = 8
        report "spi_to_uart currently supports byte-oriented c_DATA_WIDTH = 8 only"
        severity failure;

    ----------------------
    -- External-facing assignments
    o_spi_rx_read_en <= w_spi_rx_read_en;
    o_uart_data <= i_spi_rx_data;

    o_buffered_frame_count <= std_logic_vector(r_buffered_frame_count);
    o_frame_buffer_overflow_sticky <= r_frame_buffer_overflow_sticky;
    o_rx_underflow_sticky <= r_rx_underflow_sticky;
    ----------------------

    ----------------------
    -- The SPI controller RX FIFO is the byte buffer. The UART transmitter is
    -- allowed to see it as nonempty only when at least one complete response
    -- frame has been reported by i_spi_rx_frame_ready.
    o_uart_buffer_empty <= '0' when
        r_buffered_frame_count /= 0 and
        i_spi_rx_fifo_empty = '0'
        else '1';

    -- tx_frame_writer already provides the request/capture timing required by
    -- the synchronous FIFO. Only accepted UART read requests are forwarded.
    w_spi_rx_read_en <= '1' when
        i_uart_read_en = '1' and
        r_buffered_frame_count /= 0 and
        i_spi_rx_fifo_empty = '0'
        else '0';
    ----------------------

    p_MAIN : process(i_clk) is
        variable v_frame_arrived : boolean;
        variable v_frame_consumed : boolean;
        variable v_frame_overflow_event : boolean;
        variable v_underflow_event : boolean;
        variable v_received_length : natural range 0 to 255;
    begin
        if rising_edge(i_clk) then
            if i_reset = '1' then
                r_frame_state <= c_FRAME_WAIT_START;
                r_frame_length <= 0;
                r_payload_count <= 0;
                r_read_pending <= '0';

                r_buffered_frame_count <= (others => '0');

                r_frame_buffer_overflow_sticky <= '0';
                r_rx_underflow_sticky <= '0';

            else
                v_frame_arrived := false;
                v_frame_consumed := false;
                v_frame_overflow_event := false;
                v_underflow_event := false;
                v_received_length := 0;

                if i_spi_rx_frame_ready = '1' then
                    v_frame_arrived := true;
                end if;

                ----------------------
                -- Delay the accepted FIFO read by one clock. The SPI response
                -- FIFO updates i_spi_rx_data after the read edge, and the UART
                -- transmitter captures the same data on the following edge.
                r_read_pending <= w_spi_rx_read_en;
                ----------------------

                ----------------------
                -- Response frame decoder FSM
                if r_read_pending = '1' then
                    case r_frame_state is
                        when c_FRAME_WAIT_START =>
                            r_frame_length <= 0;
                            r_payload_count <= 0;

                            if i_spi_rx_data = c_START_BYTE then
                                r_frame_state <= c_FRAME_WAIT_LENGTH;
                            end if;

                        when c_FRAME_WAIT_LENGTH =>
                            v_received_length := to_integer(unsigned(i_spi_rx_data));
                            r_frame_length <= v_received_length;
                            r_payload_count <= 0;

                            if v_received_length = 0 then
                                v_frame_consumed := true;
                                r_frame_state <= c_FRAME_WAIT_START;
                            else
                                r_frame_state <= c_FRAME_RECEIVE_PAYLOAD;
                            end if;

                        when c_FRAME_RECEIVE_PAYLOAD =>
                            if r_payload_count = r_frame_length-1 then
                                r_payload_count <= 0;
                                v_frame_consumed := true;
                                r_frame_state <= c_FRAME_WAIT_START;
                            else
                                r_payload_count <= r_payload_count + 1;
                            end if;

                        when others =>
                            r_frame_length <= 0;
                            r_payload_count <= 0;
                            r_frame_state <= c_FRAME_WAIT_START;

                    end case;
                end if;
                ----------------------

                ----------------------
                -- Underflow detection
                if r_buffered_frame_count /= 0 and
                   i_spi_rx_fifo_empty = '1' and
                   r_read_pending = '0' then
                    v_underflow_event := true;
                end if;
                ----------------------

                ----------------------
                -- Buffered complete-frame counter
                if v_frame_arrived and v_frame_consumed then
                    null;

                elsif v_frame_arrived then
                    if r_buffered_frame_count = c_FRAME_BUFFER_MAX then
                        v_frame_overflow_event := true;
                    else
                        r_buffered_frame_count <= r_buffered_frame_count + 1;
                    end if;

                elsif v_frame_consumed then
                    if r_buffered_frame_count /= 0 then
                        r_buffered_frame_count <= r_buffered_frame_count - 1;
                    else
                        v_underflow_event := true;
                    end if;
                end if;
                ----------------------

                ----------------------
                -- Sticky diagnostic status
                if i_clear_status = '1' then
                    r_frame_buffer_overflow_sticky <= '0';
                    r_rx_underflow_sticky <= '0';
                else
                    if v_frame_overflow_event then
                        r_frame_buffer_overflow_sticky <= '1';
                    end if;

                    if v_underflow_event then
                        r_rx_underflow_sticky <= '1';
                    end if;
                end if;
                ----------------------
            end if;
        end if;
    end process p_MAIN;

end Behavioral;
