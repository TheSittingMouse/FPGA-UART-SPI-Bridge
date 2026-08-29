library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;


entity uart_to_spi is
    Generic (
        constant c_DATA_WIDTH : positive := 8;
        constant c_START_BYTE : std_logic_vector(7 downto 0) := x"7E";
        constant c_MAX_FRAME_LENGTH : natural := 255;
        constant c_START_BUFFER_WIDTH : positive := 4; -- stores the number of buffered start tokens
        constant c_WAIT_BUSY_TIMEOUT_CYCLES : positive := 15
    );
    Port (
        ----------------------
        -- Clock / Reset
        i_clk : in std_logic;
        i_reset : in std_logic;
        ----------------------

        ----------------------
        -- UART Receiver Interface
        -- Connect o_uart_buffer_full to the i_buffer_full input of the
        -- rx_frame_reader entity.
        i_uart_write_en : in std_logic;
        i_uart_data : in std_logic_vector(c_DATA_WIDTH-1 downto 0);
        o_uart_buffer_full : out std_logic;
        ----------------------

        ----------------------
        -- SPI Controller Command FIFO Interface
        o_spi_cmd_write_en : out std_logic;
        o_spi_cmd_data : out std_logic_vector(c_DATA_WIDTH-1 downto 0);
        i_spi_cmd_fifo_full : in std_logic;
        ----------------------

        ----------------------
        -- SPI Transaction Scheduler Interface
        o_spi_start_transaction : out std_logic;
        i_spi_busy : in std_logic;
        ----------------------

        ----------------------
        -- Sticky Diagnostic Status
        -- i_clear_status clears only the sticky diagnostic flags.
        i_clear_status : in std_logic;
        o_buffered_start_count : out std_logic_vector(c_START_BUFFER_WIDTH-1 downto 0);
        o_start_buffer_overflow_sticky : out std_logic;
        o_wait_busy_timeout_sticky : out std_logic
        ----------------------
    );
end uart_to_spi;


architecture Behavioral of uart_to_spi is

    type t_frame_state is (c_FRAME_WAIT_START, c_FRAME_WAIT_LENGTH, c_FRAME_RECEIVE_PAYLOAD, c_FRAME_DISCARD_PAYLOAD);
    type t_scheduler_state is (c_SCHEDULER_IDLE, c_SCHEDULER_WAIT_BUSY, c_SCHEDULER_WAIT_COMPLETE);

    signal r_frame_state : t_frame_state := c_FRAME_WAIT_START;
    signal r_scheduler_state : t_scheduler_state := c_SCHEDULER_IDLE;

    ----------------------
    -- Frame decoder registers
    signal r_frame_length : natural range 0 to 255 := 0;
    signal r_payload_count : natural range 0 to 255 := 0;
    signal r_discard_current_frame : std_logic := '0';
    ----------------------

    ----------------------
    -- Transaction scheduler registers
    signal r_buffered_start_count : unsigned(c_START_BUFFER_WIDTH-1 downto 0) := (others => '0');
    signal r_wait_busy_counter    : natural range 0 to c_WAIT_BUSY_TIMEOUT_CYCLES-1 := 0;
    signal r_spi_start_transaction : std_logic := '0';

    constant c_START_BUFFER_MAX : unsigned(c_START_BUFFER_WIDTH-1 downto 0) := (others => '1');
    ----------------------

    ----------------------
    -- Sticky diagnostic registers
    signal r_start_buffer_overflow_sticky : std_logic := '0';
    signal r_wait_busy_timeout_sticky     : std_logic := '0';
    ----------------------

    ----------------------
    -- Internal wires
    signal w_spi_cmd_write_en : std_logic := '0';
    ----------------------

begin

    assert c_DATA_WIDTH = 8
        report "uart_to_spi currently supports byte-oriented c_DATA_WIDTH = 8 only"
        severity failure;

    assert c_MAX_FRAME_LENGTH > 0 and c_MAX_FRAME_LENGTH <= 255
        report "c_MAX_FRAME_LENGTH must be in the range 1 to 255"
        severity failure;


    o_spi_cmd_data <= i_uart_data;
    o_spi_cmd_write_en <= w_spi_cmd_write_en;
    o_spi_start_transaction <= r_spi_start_transaction;

    o_buffered_start_count <= std_logic_vector(r_buffered_start_count);
    o_start_buffer_overflow_sticky <= r_start_buffer_overflow_sticky;
    o_wait_busy_timeout_sticky <= r_wait_busy_timeout_sticky;
    ----------------------

    ----------------------
    -- The UART byte path is not buffered again here. Valid frame bytes are
    -- forwarded directly into the SPI controller command FIFO.
    --
    -- Bytes before a recognized start byte are ignored. If the buffered-start
    -- counter is full, a new start byte is rejected before any part of that
    -- frame is written into the command FIFO.
    w_spi_cmd_write_en <= '1' when
        i_uart_write_en = '1' and
        i_spi_cmd_fifo_full = '0' and
        (
            (
                r_frame_state = c_FRAME_WAIT_LENGTH and
                r_discard_current_frame = '0'
            ) 
            or r_frame_state = c_FRAME_RECEIVE_PAYLOAD or
            (
                r_frame_state = c_FRAME_WAIT_START and
                i_uart_data = c_START_BYTE and
                r_buffered_start_count /= c_START_BUFFER_MAX
            )
        )
        else '0';
    ----------------------

    ----------------------
    -- The receiver must observe bytes while discarding an oversized frame and
    -- while rejecting a new frame because the start-token buffer is full.
    -- In states that forward bytes into the command FIFO, the FIFO full flag is
    -- passed back to the UART receiver.
    o_uart_buffer_full <= i_spi_cmd_fifo_full when
        (
            r_frame_state = c_FRAME_WAIT_LENGTH and
            r_discard_current_frame = '0'
        ) or
        r_frame_state = c_FRAME_RECEIVE_PAYLOAD or
        (
            r_frame_state = c_FRAME_WAIT_START and
            r_buffered_start_count /= c_START_BUFFER_MAX
        )
        else '0';
    ----------------------

    p_MAIN : process(i_clk) is
        variable v_frame_complete : boolean;
        variable v_start_consumed : boolean;
        variable v_start_overflow_event : boolean;
        variable v_wait_timeout_event : boolean;
        variable v_received_length : natural range 0 to 255;
    begin
        if rising_edge(i_clk) then
            if i_reset = '1' then
                r_frame_state <= c_FRAME_WAIT_START;
                r_frame_length <= 0;
                r_payload_count <= 0;
                r_discard_current_frame <= '0';

                r_scheduler_state <= c_SCHEDULER_IDLE;
                r_buffered_start_count <= (others => '0');
                r_wait_busy_counter <= 0;
                r_spi_start_transaction <= '0';

                r_start_buffer_overflow_sticky <= '0';
                r_wait_busy_timeout_sticky <= '0';

            else
                v_frame_complete := false;
                v_start_consumed := false;
                v_start_overflow_event := false;
                v_wait_timeout_event := false;
                v_received_length := 0;

                -- Start is always a one-clock pulse.
                r_spi_start_transaction <= '0';

                ----------------------
                -- Transaction scheduler FSM
                case r_scheduler_state is
                    when c_SCHEDULER_IDLE =>
                        r_wait_busy_counter <= 0;

                        if r_buffered_start_count /= 0 and i_spi_busy = '0' then
                            r_spi_start_transaction <= '1';
                            r_scheduler_state <= c_SCHEDULER_WAIT_BUSY;
                        end if;

                    when c_SCHEDULER_WAIT_BUSY =>
                        if i_spi_busy = '1' then
                            -- The SPI controller acknowledged the start pulse.
                            v_start_consumed := true;
                            r_wait_busy_counter <= 0;
                            r_scheduler_state <= c_SCHEDULER_WAIT_COMPLETE;

                        elsif r_wait_busy_counter = c_WAIT_BUSY_TIMEOUT_CYCLES-1 then
                            -- Go back to idle and try again.
                            v_wait_timeout_event := true;
                            r_wait_busy_counter <= 0;
                            r_scheduler_state <= c_SCHEDULER_IDLE;

                        else
                            r_wait_busy_counter <= r_wait_busy_counter + 1;
                        end if;

                    when c_SCHEDULER_WAIT_COMPLETE =>
                        if i_spi_busy = '0' then
                            r_scheduler_state <= c_SCHEDULER_IDLE;
                        end if;

                    when others =>
                        r_wait_busy_counter <= 0;
                        r_scheduler_state <= c_SCHEDULER_IDLE;

                end case;
                ----------------------

                ----------------------
                -- UART frame decoder FSM
                case r_frame_state is
                    when c_FRAME_WAIT_START =>
                        r_frame_length <= 0;
                        r_payload_count <= 0;
                        r_discard_current_frame <= '0';

                        if i_uart_write_en = '1' and i_uart_data = c_START_BYTE then
                            if r_buffered_start_count = c_START_BUFFER_MAX then
                                -- Consume and discard the complete rejected frame
                                -- so payload bytes cannot be mistaken for a new
                                -- start byte while the token buffer is full.
                                v_start_overflow_event := true;
                                r_discard_current_frame <= '1';
                                r_frame_state <= c_FRAME_WAIT_LENGTH;

                            elsif i_spi_cmd_fifo_full = '0' then
                                r_frame_state <= c_FRAME_WAIT_LENGTH;
                            end if;
                        end if;

                    when c_FRAME_WAIT_LENGTH =>
                        if i_uart_write_en = '1' and (r_discard_current_frame = '1' or w_spi_cmd_write_en = '1') then
                            v_received_length := to_integer(unsigned(i_uart_data));
                            r_frame_length <= v_received_length;
                            r_payload_count <= 0;

                            if r_discard_current_frame = '1' then
                                if v_received_length = 0 then
                                    r_discard_current_frame <= '0';
                                    r_frame_state <= c_FRAME_WAIT_START;
                                else
                                    r_frame_state <= c_FRAME_DISCARD_PAYLOAD;
                                end if;

                            elsif v_received_length = 0 then
                                -- Frame is forwarded but invalid.
                                v_frame_complete := true;
                                r_frame_state <= c_FRAME_WAIT_START;

                            elsif v_received_length > c_MAX_FRAME_LENGTH then
                                -- The SPI engine will reject the header. Rest of the frame is discarded.
                                v_frame_complete := true;
                                r_discard_current_frame <= '1';
                                r_frame_state <= c_FRAME_DISCARD_PAYLOAD;

                            else
                                r_frame_state <= c_FRAME_RECEIVE_PAYLOAD;
                            end if;
                        end if;

                    when c_FRAME_RECEIVE_PAYLOAD =>
                        if w_spi_cmd_write_en = '1' then
                            if r_payload_count = r_frame_length-1 then
                                r_payload_count <= 0;
                                v_frame_complete := true;
                                r_frame_state <= c_FRAME_WAIT_START;
                            else
                                r_payload_count <= r_payload_count + 1;
                            end if;
                        end if;

                    when c_FRAME_DISCARD_PAYLOAD =>
                        if i_uart_write_en = '1' then
                            if r_payload_count = r_frame_length-1 then
                                r_payload_count <= 0;
                                r_discard_current_frame <= '0';
                                r_frame_state <= c_FRAME_WAIT_START;
                            else
                                r_payload_count <= r_payload_count + 1;
                            end if;
                        end if;

                    when others =>
                        r_frame_length <= 0;
                        r_payload_count <= 0;
                        r_discard_current_frame <= '0';
                        r_frame_state <= c_FRAME_WAIT_START;

                end case;
                ----------------------

                ----------------------
                -- Buffered transaction-start counter
                if v_frame_complete and v_start_consumed then
                    null;
                elsif v_frame_complete then
                    if r_buffered_start_count = c_START_BUFFER_MAX then
                        v_start_overflow_event := true;
                    else
                        r_buffered_start_count <= r_buffered_start_count + 1;
                    end if;

                elsif v_start_consumed then
                    if r_buffered_start_count /= 0 then
                        r_buffered_start_count <= r_buffered_start_count - 1;
                    end if;
                end if;
                ----------------------

                ----------------------
                -- Sticky diagnostic status
                if i_clear_status = '1' then
                    r_start_buffer_overflow_sticky <= '0';
                    r_wait_busy_timeout_sticky <= '0';
                else
                    if v_start_overflow_event then
                        r_start_buffer_overflow_sticky <= '1';
                    end if;

                    if v_wait_timeout_event then
                        r_wait_busy_timeout_sticky <= '1';
                    end if;
                end if;
                ----------------------
            end if;
        end if;
    end process p_MAIN;

end Behavioral;
