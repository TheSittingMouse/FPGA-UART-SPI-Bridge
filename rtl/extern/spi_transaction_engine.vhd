-----------------------------------------------------------------------------------
----------------------------- SPI Transaction Engine ------------------------------
-----------------------------------------------------------------------------------

-- AUTHOR: Ozan Cem Baş

-- DESCRIPTION:
-- This transaction engine was designed to work with the spi master I wrote in order
-- to be able to send and receive variable-length frames of data. It is designed to be
-- used with a synchronous FIFO for the TX and RX data.
-- 
-- The engine expects a frame to be sent to the TX FIFO in the following order and format:
--    {A start byte (default 0x7E)} | {A length byte (1-255)} | {The payload bytes (length as specified in the length byte)}

-- Engine will read the TX FIFO until it has finished reading the specified number of payload bytes.
-- If the FIFO is empty before the specified number of payload bytes have been read, the engine will enter an error state.
-- If the specified number of payload bytes is smaller than the actual payload lenght, the rest 
-- of the payload will be ignored. The remaining bytes will be discarded until the next start byte is found.
--
--
-- FUTURE WORK NOTES TO SELF:
-- 1. Add the start byte and frame lenght bytes to the RX FIFO output, otherwise the output is useless.
-- 2. Perhaps fix the spi_master rx issue some day.
-- 3. More extensive TESTING!!!
-- 4. Build some more advanced FIFO's and consider compatibility with the transaction engine.
------------------------------------------------------------------------------------


library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;


entity spi_transaction_engine is
    Generic(
        constant c_DATA_WIDTH : positive := 8;
        constant c_START_BYTE : std_logic_vector(7 downto 0) := x"7E";
        constant c_MAX_FRAME_LENGTH : natural := 255;
        constant c_ENABLE_TIMEOUT : boolean := true;
        constant c_TIMEOUT_CYCLES : natural := 100000
    );
    Port(
        i_clk : in std_logic;
        i_rst : in std_logic;

        -----------------------------------
        -- TX Command FIFO I/O
        -- Designed for fifo_queue is a registered-output synchronous FIFO.
        i_tx_frame_ready : in std_logic;
        i_tx_fifo_empty : in std_logic;
        o_tx_fifo_read_en : out std_logic;
        i_tx_fifo_data : in std_logic_vector(c_DATA_WIDTH-1 downto 0);
        -----------------------------------

        -----------------------------------
        -- RX Response FIFO I/O
        o_rx_frame_ready : out std_logic;
        i_rx_fifo_full : in std_logic;
        o_rx_fifo_write_en : out std_logic;
        o_rx_fifo_data : out std_logic_vector(c_DATA_WIDTH-1 downto 0);
        -----------------------------------

        -----------------------------------
        -- SPI Master Control I/O
        o_master_tx_data : out std_logic_vector(c_DATA_WIDTH-1 downto 0);
        o_master_tx_valid : out std_logic;
        i_master_tx_ready : in std_logic;

        i_master_rx_data : in std_logic_vector(c_DATA_WIDTH-1 downto 0);
        i_master_rx_ready : in std_logic;
        o_master_rx_valid : out std_logic;

        i_master_tx_buffer_full : in std_logic;
        i_master_busy : in std_logic;
        i_master_rx_overrun : in std_logic;
        -----------------------------------

        -----------------------------------
        -- Diagnosis/Error Flags
        o_busy : out std_logic;
        o_done : out std_logic;
        o_error : out std_logic;
        o_error_code : out std_logic_vector(3 downto 0)
        -----------------------------------
    );
end spi_transaction_engine;


architecture Behavioral of spi_transaction_engine is
    subtype t_byte is std_logic_vector(c_DATA_WIDTH-1 downto 0);
    subtype t_error_code is std_logic_vector(3 downto 0);

    constant c_ERR_NONE : t_error_code := x"0";
    constant c_ERR_INPUT_UNDERFLOW : t_error_code := x"1";
    constant c_ERR_INVALID_LENGTH : t_error_code := x"2";
    constant c_ERR_RX_FULL_AT_START : t_error_code := x"3";
    constant c_ERR_RX_OVERFLOW : t_error_code := x"4";
    constant c_ERR_SPI_TX_TIMEOUT : t_error_code := x"5";
    constant c_ERR_UNEXPECTED_STATE : t_error_code := x"6";

    -- spi_master capacity: one active byte plus one lookahead byte.
    constant c_MASTER_TX_CAPACITY : natural := 2;

    type t_state is (
        IDLE,
        SEARCH_START_READ,
        SEARCH_START_SETTLE,
        SEARCH_START_CAPTURE,
        READ_LENGTH,
        WAIT_LENGTH_SETTLE,
        WAIT_LENGTH_CAPTURE,
        VALIDATE_LENGTH,
        
        WRITE_RX_START,
        WAIT_RX_START_COMMIT,
        WRITE_RX_LENGTH,
        WAIT_RX_LENGTH_COMMIT,
        
        WAIT_PIPELINE_ROOM,
        READ_PAYLOAD_BYTE,
        WAIT_PAYLOAD_BYTE_SETTLE,
        WAIT_PAYLOAD_BYTE_CAPTURE,
        WAIT_SPI_ACCEPT,
        WAIT_ALL_RX_DONE,
        DONE,
        ERROR_STATE
    );

    signal r_state : t_state := IDLE;

    signal r_frame_len : natural range 0 to 255 := 0;

    -- r_fifo_count = payload bytes already fetched from the command FIFO.
    -- r_tx_count = payload bytes actually accepted by the SPI master.
    -- r_rx_count = response bytes written into the RX FIFO.
    signal r_fifo_count : natural range 0 to 255 := 0;
    signal r_tx_count : natural range 0 to 255 := 0;
    signal r_rx_count : natural range 0 to 255 := 0;

    signal r_timeout_count : natural := 0;
    signal r_payload_byte : t_byte := (others => '0');

    -- After pulsing o_master_rx_valid, ignore i_master_rx_ready for one clock.
    -- The SPI master sees the registered acknowledge one clock later.
    signal r_rx_ack_wait : std_logic := '0';

    signal r_tx_fifo_read_en : std_logic := '0';
    signal r_rx_fifo_write_en : std_logic := '0';
    signal r_rx_frame_ready : std_logic := '0';
    signal r_rx_fifo_data : t_byte := (others => '0');

    signal r_master_tx_data : t_byte := (others => '0');
    signal r_master_tx_valid : std_logic := '0';
    signal r_master_rx_valid : std_logic := '0';

    signal r_done : std_logic := '0';
    signal r_error : std_logic := '0';
    signal r_error_code : t_error_code := c_ERR_NONE;

    function f_spi_transfer_active(s : t_state) return boolean is
    begin
        return s = WAIT_PIPELINE_ROOM or
               s = READ_PAYLOAD_BYTE or
               s = WAIT_PAYLOAD_BYTE_SETTLE or
               s = WAIT_PAYLOAD_BYTE_CAPTURE or
               s = WAIT_SPI_ACCEPT or
               s = WAIT_ALL_RX_DONE;
    end function;

    function f_master_tx_slot_available(
        tx_count : natural;
        rx_count : natural
    ) return boolean is
    begin
        -- tx_count - rx_count is the number of bytes accepted by the SPI master
        -- that have not yet produced an RX byte. Keep that below the two-slot
        -- capacity of the master.
        return tx_count < rx_count + c_MASTER_TX_CAPACITY;
    end function;

begin

    assert c_DATA_WIDTH = 8
        report "spi_transaction_engine currently supports byte-oriented c_DATA_WIDTH = 8 only"
        severity failure;

    assert c_MAX_FRAME_LENGTH > 0 and c_MAX_FRAME_LENGTH <= 255
        report "c_MAX_FRAME_LENGTH must be in the range 1 to 255"
        severity failure;

    o_tx_fifo_read_en <= r_tx_fifo_read_en;
    o_rx_fifo_write_en <= r_rx_fifo_write_en;
    o_rx_fifo_data <= r_rx_fifo_data;
    o_rx_frame_ready <= r_rx_frame_ready;

    o_master_tx_data <= r_master_tx_data;
    o_master_tx_valid <= r_master_tx_valid;
    o_master_rx_valid <= r_master_rx_valid;

    o_busy <= '1' when r_state /= IDLE and r_state /= DONE and r_state /= ERROR_STATE else '0';
    o_done <= r_done;
    o_error <= r_error;
    o_error_code <= r_error_code;

    p_MAIN : process(i_clk)
        variable v_rx_fatal_error : boolean;
    begin
        if rising_edge(i_clk) then
            v_rx_fatal_error := false;

            if i_rst = '1' then
                r_state <= IDLE;

                r_frame_len <= 0;
                r_fifo_count <= 0;
                r_tx_count <= 0;
                r_rx_count <= 0;
                r_timeout_count <= 0;
                r_payload_byte <= (others => '0');
                r_rx_ack_wait <= '0';

                r_tx_fifo_read_en <= '0';
                r_rx_fifo_write_en <= '0';
                r_rx_frame_ready <= '0';
                r_rx_fifo_data <= (others => '0');

                r_master_tx_data <= (others => '0');
                r_master_tx_valid <= '0';
                r_master_rx_valid <= '0';

                r_done <= '0';
                r_error <= '0';
                r_error_code <= c_ERR_NONE;

            else
                -- Default values
                r_tx_fifo_read_en <= '0';
                r_rx_fifo_write_en <= '0';
                r_rx_frame_ready <= '0';
                r_master_tx_valid <= '0';
                r_master_rx_valid <= '0';
                r_done <= '0';
                r_error <= '0';

                ------------------------------------
                -- RX handling
                if f_spi_transfer_active(r_state) then
                    if i_master_rx_overrun = '1' then
                        r_error <= '1';
                        r_error_code <= c_ERR_RX_OVERFLOW;
                        r_state <= ERROR_STATE;
                        v_rx_fatal_error := true;

                    elsif r_rx_ack_wait = '1' then
                        r_rx_ack_wait <= '0';

                    elsif i_master_rx_ready = '1' then
                        if r_rx_count >= r_frame_len then
                            r_error <= '1';
                            r_error_code <= c_ERR_RX_OVERFLOW;
                            r_state <= ERROR_STATE;
                            v_rx_fatal_error := true;

                        elsif i_rx_fifo_full = '1' then
                            r_error <= '1';
                            r_error_code <= c_ERR_RX_OVERFLOW;
                            r_state <= ERROR_STATE;
                            v_rx_fatal_error := true;

                        else
                            r_rx_fifo_data <= i_master_rx_data;
                            r_rx_fifo_write_en <= '1';
                            r_master_rx_valid <= '1';
                            r_rx_ack_wait <= '1';
                            r_rx_count <= r_rx_count + 1;
                        end if;
                    end if;
                else
                    r_rx_ack_wait <= '0';
                end if;
                ------------------------------------

                ------------------------------------
                -- Main State Machine
                if not v_rx_fatal_error then
                    case r_state is
                        when IDLE =>
                            r_frame_len <= 0;
                            r_fifo_count <= 0;
                            r_tx_count <= 0;
                            r_rx_count <= 0;
                            r_timeout_count <= 0;
                            r_payload_byte <= (others => '0');
                            r_rx_ack_wait <= '0';

                            if i_tx_frame_ready = '1' then
                                if i_rx_fifo_full = '1' then
                                    r_error <= '1';
                                    r_error_code <= c_ERR_RX_FULL_AT_START;
                                    r_state <= ERROR_STATE;
                                else
                                    r_state <= SEARCH_START_READ;
                                end if;
                            end if;

                        when SEARCH_START_READ =>
                            -- Requests bytes from the TX FIFO until the start byte is found.
                            if i_tx_fifo_empty = '1' then
                                r_error <= '1';
                                r_error_code <= c_ERR_INPUT_UNDERFLOW;
                                r_state <= ERROR_STATE;
                            else
                                -- Implemented for synchronous FIFO.
                                -- The FIFO will update o_read_data on the next clock edge.
                                r_tx_fifo_read_en <= '1';
                                r_state <= SEARCH_START_SETTLE;
                            end if;

                        when SEARCH_START_SETTLE =>
                            -- Just a wait state. Without these the FIFO reading was troublesome.
                            r_state <= SEARCH_START_CAPTURE;

                        when SEARCH_START_CAPTURE =>
                            -- Look for the starting byte.
                            if i_tx_fifo_data = c_START_BYTE then
                                r_state <= READ_LENGTH;
                            else
                                r_state <= SEARCH_START_READ;
                            end if;

                        when READ_LENGTH =>
                            -- Same request-fetch logic for the frame lenght byte.
                            if i_tx_fifo_empty = '1' then
                                r_error <= '1';
                                r_error_code <= c_ERR_INPUT_UNDERFLOW;
                                r_state <= ERROR_STATE;
                            else
                                r_tx_fifo_read_en <= '1';
                                r_state <= WAIT_LENGTH_SETTLE;
                            end if;

                        when WAIT_LENGTH_SETTLE =>
                            -- Allow fifo_queue to update o_read_data with the length byte.
                            r_state <= WAIT_LENGTH_CAPTURE;

                        when WAIT_LENGTH_CAPTURE =>
                            r_frame_len <= to_integer(unsigned(i_tx_fifo_data));
                            r_state <= VALIDATE_LENGTH;

                        --------------------------------------------------------------
--                        when VALIDATE_LENGTH =>
--                            if r_frame_len = 0 or r_frame_len > c_MAX_FRAME_LENGTH then
--                                r_error <= '1';
--                                r_error_code <= c_ERR_INVALID_LENGTH;
--                                r_state <= ERROR_STATE;
--                            else
--                                r_fifo_count <= 0;
--                                r_tx_count <= 0;
--                                r_rx_count <= 0;
--                                r_rx_ack_wait <= '0';
--                                r_timeout_count <= 0;
--                                r_state <= WAIT_PIPELINE_ROOM;
--                            end if;

                        when VALIDATE_LENGTH =>
                            if r_frame_len = 0 or r_frame_len > c_MAX_FRAME_LENGTH then
                                r_error <= '1';
                                r_error_code <= c_ERR_INVALID_LENGTH;
                                r_state <= ERROR_STATE;
                            else
                                r_fifo_count <= 0;
                                r_tx_count <= 0;
                                r_rx_count <= 0;
                                r_rx_ack_wait <= '0';
                                r_timeout_count <= 0;
                        
                                -- Emit the RX frame header before starting the SPI transfer.
                                r_state <= WRITE_RX_START;
                            end if;
                            
                        when WRITE_RX_START =>
                            if i_rx_fifo_full = '1' then
                                r_error <= '1';
                                r_error_code <= c_ERR_RX_FULL_AT_START;
                                r_state <= ERROR_STATE;
                            else
                                r_rx_fifo_data <= c_START_BYTE;
                                r_rx_fifo_write_en <= '1';
                                r_state <= WAIT_RX_START_COMMIT;
                            end if;
                        
                        when WAIT_RX_START_COMMIT =>
                            -- r_rx_fifo_write_en is registered. This cycle allows the
                            -- synchronous FIFO to consume the previous write request and
                            -- update its full flag before another write is requested.
                            r_state <= WRITE_RX_LENGTH;
                        
                        when WRITE_RX_LENGTH =>
                            if i_rx_fifo_full = '1' then
                                r_error <= '1';
                                r_error_code <= c_ERR_RX_OVERFLOW;
                                r_state <= ERROR_STATE;
                            else
                                r_rx_fifo_data <= std_logic_vector(
                                    to_unsigned(r_frame_len, c_DATA_WIDTH)
                                );
                                r_rx_fifo_write_en <= '1';
                                r_state <= WAIT_RX_LENGTH_COMMIT;
                            end if;
                        
                        when WAIT_RX_LENGTH_COMMIT =>
                            -- Ensure the length byte has been presented to the FIFO before
                            -- permitting the SPI transaction to begin.
                            r_timeout_count <= 0;
                            r_state <= WAIT_PIPELINE_ROOM;
                        --------------------------------------------------------------------

                        when WAIT_PIPELINE_ROOM =>
                            if r_fifo_count >= r_frame_len then
                                r_timeout_count <= 0;
                                r_state <= WAIT_ALL_RX_DONE;

                            elsif f_master_tx_slot_available(r_tx_count, r_rx_count) then
                                r_timeout_count <= 0;
                                r_state <= READ_PAYLOAD_BYTE;

                            elsif c_ENABLE_TIMEOUT and r_timeout_count >= c_TIMEOUT_CYCLES then
                                r_error <= '1';
                                r_error_code <= c_ERR_SPI_TX_TIMEOUT;
                                r_state <= ERROR_STATE;

                            else
                                r_timeout_count <= r_timeout_count + 1;
                            end if;

                        when READ_PAYLOAD_BYTE =>
                            if r_fifo_count >= r_frame_len then
                                -- Should normally be reached through WAIT_PIPELINE_ROOM.
                                r_timeout_count <= 0;
                                r_state <= WAIT_ALL_RX_DONE;

                            elsif i_tx_fifo_empty = '1' then
                                -- This check is made BEFORE issuing the FIFO pop.
                                -- Do not re-check empty in the capture state: the
                                -- final payload byte legitimately makes empty go
                                -- high before this engine can sample o_read_data.
                                r_error <= '1';
                                r_error_code <= c_ERR_INPUT_UNDERFLOW;
                                r_state <= ERROR_STATE;

                            elsif i_rx_fifo_full = '1' then
                                r_error <= '1';
                                r_error_code <= c_ERR_RX_OVERFLOW;
                                r_state <= ERROR_STATE;

                            else
                                r_tx_fifo_read_en <= '1';
                                r_state <= WAIT_PAYLOAD_BYTE_SETTLE;
                            end if;

                        when WAIT_PAYLOAD_BYTE_SETTLE =>
                            -- Allow fifo_queue to perform the registered read.
                            r_state <= WAIT_PAYLOAD_BYTE_CAPTURE;

                        when WAIT_PAYLOAD_BYTE_CAPTURE =>
                            -- Now the byte requested two clocks ago is stable.
                            -- Count this as a FIFO fetch, then hold it for the
                            -- SPI-master valid/ready handshake.
                            r_payload_byte <= i_tx_fifo_data;
                            r_master_tx_data <= i_tx_fifo_data;
                            r_master_tx_valid <= '1';
                            r_fifo_count <= r_fifo_count + 1;
                            r_timeout_count <= 0;
                            r_state <= WAIT_SPI_ACCEPT;

                        when WAIT_SPI_ACCEPT =>
                            -- Hold the same byte stable until accepted. Use
                            -- i_master_tx_ready as the handshake contract. The
                            -- buffer_full signal is status/debug; ready already
                            -- encodes whether the master can accept this edge.
                            r_master_tx_data <= r_payload_byte;
                            r_master_tx_valid <= '1';

                            if i_master_tx_ready = '1' then
                                r_master_tx_valid <= '0';
                                r_tx_count <= r_tx_count + 1;
                                r_timeout_count <= 0;

                                if r_tx_count + 1 = r_frame_len then
                                    r_state <= WAIT_ALL_RX_DONE;
                                else
                                    r_state <= WAIT_PIPELINE_ROOM;
                                end if;

                            elsif c_ENABLE_TIMEOUT and r_timeout_count >= c_TIMEOUT_CYCLES then
                                r_master_tx_valid <= '0';
                                r_error <= '1';
                                r_error_code <= c_ERR_SPI_TX_TIMEOUT;
                                r_state <= ERROR_STATE;

                            else
                                r_timeout_count <= r_timeout_count + 1;
                            end if;

                        when WAIT_ALL_RX_DONE =>
                            if r_rx_count = r_frame_len and r_rx_ack_wait = '0' then
                                r_state <= DONE;
                            elsif c_ENABLE_TIMEOUT and r_timeout_count >= c_TIMEOUT_CYCLES then
                                r_error <= '1';
                                r_error_code <= c_ERR_SPI_TX_TIMEOUT;
                                r_state <= ERROR_STATE;
                            else
                                r_timeout_count <= r_timeout_count + 1;
                            end if;

                        when DONE =>
                            r_done <= '1';
                            r_rx_frame_ready <= '1';
                            r_error_code <= c_ERR_NONE;
                            r_state <= IDLE;

                        when ERROR_STATE =>
                            r_state <= IDLE;

                        when others =>
                            r_error <= '1';
                            r_error_code <= c_ERR_UNEXPECTED_STATE;
                            r_state <= ERROR_STATE;
                    end case;
                end if;
            end if;
        end if;
    end process p_MAIN;

end Behavioral;
