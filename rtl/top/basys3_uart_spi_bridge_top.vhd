library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;


entity basys3_uart_spi_bridge_top is
    Generic (
        -- Common Parameters
        constant c_DATA_WIDTH       : positive := 8;
        constant c_CLK_FREQ         : positive := 100_000_000;
        constant c_UART_BAUD        : positive := 9600;
        constant c_START_BYTE       : std_logic_vector(7 downto 0) := x"7E";
        constant c_MAX_FRAME_LENGTH : natural := 255;

        -- UART-to-SPI Bridge Parameters
        constant c_START_BUFFER_WIDTH       : positive := 4;
        constant c_WAIT_BUSY_TIMEOUT_CYCLES : positive := 15;

        -- SPI-to-UART Bridge Parameters
        constant c_FRAME_BUFFER_WIDTH : positive := 8;

        -- SPI Controller Parameters
        constant c_SPI_FREQ       : positive := 1_000_000;
        constant c_SPI_CPOL       : std_logic := '1';
        constant c_SPI_CPHA       : std_logic := '1';
        constant c_ENABLE_TIMEOUT : boolean := true;
        constant c_TIMEOUT_CYCLES : natural := 100_000;
        constant c_TX_FIFO_DEPTH  : natural := 512;
        constant c_RX_FIFO_DEPTH  : natural := 512;

        -- Button Debouncer Parameters
        constant c_DEBOUNCE_CYCLES : natural := 1_000_000
    );
    Port (
        -- Basys3 Clock
        i_clk : in std_logic;

        -- Basys3 Buttons
        -- BTNC: global reset
        -- BTNU: clear sticky status flags
        i_btn_c : in std_logic;
        i_btn_u : in std_logic;

        -- Basys3 Switches
        -- SW0 selects the LED diagnostic page.
        i_sw : in std_logic_vector(15 downto 0);

        -- Basys3 LEDs
        o_led : out std_logic_vector(15 downto 0);

        -- Basys3 USB-UART Pins
        i_uart_rx : in std_logic;
        o_uart_tx : out std_logic;

        -- External SPI Pins
        -- o_spi_clk  <= JB1
        -- o_spi_ss   <= JB2
        -- o_spi_mosi <= JB3
        -- o_spi_miso <= JB4
        o_spi_sck : out std_logic;
        o_spi_ss : out std_logic;
        o_spi_mosi : out std_logic;
        i_spi_miso : in std_logic
    );
end basys3_uart_spi_bridge_top;


architecture Behavioral of basys3_uart_spi_bridge_top is

    -- Debounced button signals
    signal w_reset_button_level : std_logic := '0';
    signal w_reset_button_pulse : std_logic := '0';
    signal w_clear_status_button_level : std_logic := '0';
    signal w_clear_status_button_pulse : std_logic := '0';

    signal w_reset : std_logic := '0';
    signal w_clear_status : std_logic := '0';
    
    -- UART receiver wires
    signal w_uart_rx_write_en : std_logic := '0';
    signal w_uart_rx_data : std_logic_vector(c_DATA_WIDTH-1 downto 0) := (others => '0');
    signal w_uart_rx_buffer_full : std_logic := '0';
    
    -- UART-to-SPI bridge wires
    signal w_spi_cmd_write_en : std_logic := '0';
    signal w_spi_cmd_data : std_logic_vector(c_DATA_WIDTH-1 downto 0) := (others => '0');
    signal w_spi_start_transaction : std_logic := '0';

    signal w_buffered_start_count : std_logic_vector(c_START_BUFFER_WIDTH-1 downto 0) := (others => '0');
    signal w_start_buffer_overflow_sticky : std_logic := '0';
    signal w_wait_busy_timeout_sticky : std_logic := '0';
    
    -- SPI controller command FIFO wires
    signal w_cmd_fifo_full : std_logic := '0';
    signal w_cmd_fifo_empty : std_logic := '1';

    -- SPI controller response FIFO wires
    signal w_spi_rx_read_en : std_logic := '0';
    signal w_spi_rx_data : std_logic_vector(c_DATA_WIDTH-1 downto 0) := (others => '0');
    signal w_spi_rx_fifo_full : std_logic := '0';
    signal w_spi_rx_fifo_empty : std_logic := '1';

    -- SPI controller live status wires
    signal w_spi_busy : std_logic := '0';
    signal w_spi_done : std_logic := '0';
    signal w_spi_error : std_logic := '0';
    signal w_spi_error_code : std_logic_vector(3 downto 0) := (others => '0');
    signal w_spi_rx_frame_ready : std_logic := '0';
    
    -- SPI controller sticky status wires
    signal w_spi_done_sticky : std_logic := '0';
    signal w_spi_error_sticky : std_logic := '0';
    signal w_spi_error_code_sticky : std_logic_vector(3 downto 0) := (others => '0');
    signal w_spi_rx_frame_ready_sticky : std_logic := '0';
    signal w_spi_master_rx_overrun_sticky : std_logic := '0';

    -- SPI-to-UART bridge wires
    signal w_uart_tx_read_en : std_logic := '0';
    signal w_uart_tx_buffer_empty : std_logic := '1';
    signal w_uart_tx_data : std_logic_vector(c_DATA_WIDTH-1 downto 0) := (others => '0');

    signal w_buffered_frame_count : std_logic_vector(c_FRAME_BUFFER_WIDTH-1 downto 0) := (others => '0');
    signal w_frame_buffer_overflow_sticky : std_logic := '0';
    signal w_rx_underflow_sticky : std_logic := '0';

    -- Four-bit LED views of the diagnostic counters
    signal w_buffered_start_count_led : std_logic_vector(3 downto 0) := (others => '0');
    signal w_buffered_frame_count_led : std_logic_vector(3 downto 0) := (others => '0');

begin

    assert c_DATA_WIDTH = 8
        report "basys3_uart_spi_bridge_top currently supports c_DATA_WIDTH = 8 only"
        severity failure;

    -- Top-level control assignments
    w_reset <= w_reset_button_level;
    w_clear_status <= w_clear_status_button_pulse;

    w_buffered_start_count_led <= std_logic_vector(
        resize(unsigned(w_buffered_start_count), w_buffered_start_count_led'length)
    );

    w_buffered_frame_count_led <= std_logic_vector(
        resize(unsigned(w_buffered_frame_count), w_buffered_frame_count_led'length)
    );

    -- LED diagnostic pages
    --
    -- SW0 = 0: normal operation
    --   LED[3:0]   buffered UART-to-SPI transaction count
    --   LED[7:4]   buffered SPI-to-UART response count
    --   LED[8]     SPI busy
    --   LED[9]     command FIFO full
    --   LED[10]    command FIFO empty
    --   LED[11]    response FIFO full
    --   LED[12]    response FIFO empty
    --   LED[13]    transaction done sticky
    --   LED[14]    response frame ready sticky
    --   LED[15]    controller error sticky
    --
    -- SW0 = 1: detailed errors / live events
    --   LED[3:0]   controller sticky error code
    --   LED[4]     controller error sticky
    --   LED[5]     SPI master RX overrun sticky
    --   LED[6]     UART-to-SPI start-buffer overflow sticky
    --   LED[7]     UART-to-SPI WAIT_BUSY timeout sticky
    --   LED[8]     SPI-to-UART frame-buffer overflow sticky
    --   LED[9]     SPI-to-UART RX underflow sticky
    --   LED[10]    UART receiver backpressure/full
    --   LED[11]    live transaction done pulse
    --   LED[12]    live controller error
    --   LED[13]    live response frame-ready pulse
    --   LED[14]    SPI start-transaction pulse
    --   LED[15]    clear-status button pulse
    p_LED_OUTPUT : process(all) is
    begin
        o_led <= (others => '0');

        if i_sw(0) = '0' then
            o_led(3 downto 0) <= w_buffered_start_count_led;
            o_led(7 downto 4) <= w_buffered_frame_count_led;
            o_led(8) <= w_spi_busy;
            o_led(9) <= w_cmd_fifo_full;
            o_led(10) <= w_cmd_fifo_empty;
            o_led(11) <= w_spi_rx_fifo_full;
            o_led(12) <= w_spi_rx_fifo_empty;
            o_led(13) <= w_spi_done_sticky;
            o_led(14) <= w_spi_rx_frame_ready_sticky;
            o_led(15) <= w_spi_error_sticky;
        else
            o_led(3 downto 0) <= w_spi_error_code_sticky;
            o_led(4) <= w_spi_error_sticky;
            o_led(5) <= w_spi_master_rx_overrun_sticky;
            o_led(6) <= w_start_buffer_overflow_sticky;
            o_led(7) <= w_wait_busy_timeout_sticky;
            o_led(8) <= w_frame_buffer_overflow_sticky;
            o_led(9) <= w_rx_underflow_sticky;
            o_led(10) <= w_uart_rx_buffer_full;
            o_led(11) <= w_spi_done;
            o_led(12) <= w_spi_error;
            o_led(13) <= w_spi_rx_frame_ready;
            o_led(14) <= w_spi_start_transaction;
            o_led(15) <= w_clear_status;
        end if;
    end process p_LED_OUTPUT;
    
    
    -- Reset Button Debouncer
    u_reset_button_debouncer : entity work.button_debouncer
        generic map (
            c_DEBOUNCE_CYCLES => c_DEBOUNCE_CYCLES
        )
        port map (
            i_clk => i_clk,
            i_rst => '0',
            i_btn_raw => i_btn_c,
            o_debounced => w_reset_button_level,
            o_single_clk_pulse => w_reset_button_pulse
        );


    -- Clear-status Button Debouncer
    u_clear_status_button_debouncer : entity work.button_debouncer
        generic map (
            c_DEBOUNCE_CYCLES => c_DEBOUNCE_CYCLES
        )
        port map (
            i_clk => i_clk,
            i_rst => w_reset,
            i_btn_raw => i_btn_u,
            o_debounced => w_clear_status_button_level,
            o_single_clk_pulse => w_clear_status_button_pulse
        );


    -- UART Receiver
    u_uart_rx : entity work.rx_frame_reader
        generic map (
            c_WIDTH => c_DATA_WIDTH,
            c_UART_BAUD => c_UART_BAUD,
            c_CLK_FREQ => c_CLK_FREQ
        )
        port map (
            i_clk => i_clk,
            i_reset => w_reset,
            i_buffer_full => w_uart_rx_buffer_full,
            i_rx_port => i_uart_rx,

            o_write_en => w_uart_rx_write_en,
            o_read_byte => w_uart_rx_data
        );


    -- UART-to-SPI Bridge
    u_uart_to_spi : entity work.uart_to_spi
        generic map (
            c_DATA_WIDTH => c_DATA_WIDTH,
            c_START_BYTE => c_START_BYTE,
            c_MAX_FRAME_LENGTH => c_MAX_FRAME_LENGTH,
            c_START_BUFFER_WIDTH => c_START_BUFFER_WIDTH,
            c_WAIT_BUSY_TIMEOUT_CYCLES => c_WAIT_BUSY_TIMEOUT_CYCLES
        )
        port map (
            i_clk => i_clk,
            i_reset => w_reset,

            i_uart_write_en => w_uart_rx_write_en,
            i_uart_data => w_uart_rx_data,
            o_uart_buffer_full => w_uart_rx_buffer_full,

            o_spi_cmd_write_en => w_spi_cmd_write_en,
            o_spi_cmd_data => w_spi_cmd_data,
            i_spi_cmd_fifo_full => w_cmd_fifo_full,

            o_spi_start_transaction => w_spi_start_transaction,
            i_spi_busy => w_spi_busy,

            i_clear_status => w_clear_status,
            o_buffered_start_count => w_buffered_start_count,
            o_start_buffer_overflow_sticky => w_start_buffer_overflow_sticky,
            o_wait_busy_timeout_sticky => w_wait_busy_timeout_sticky
        );


    -- SPI Controller
    u_spi_controller : entity work.spi_controller
        generic map (
            c_DATA_WIDTH => c_DATA_WIDTH,
            c_MAIN_CLK_FREQ => c_CLK_FREQ,
            c_SPI_FREQ => c_SPI_FREQ,
            c_CPOL => c_SPI_CPOL,
            c_CPHA => c_SPI_CPHA,
            c_START_BYTE => c_START_BYTE,
            c_MAX_FRAME_LENGTH => c_MAX_FRAME_LENGTH,
            c_ENABLE_TIMEOUT => c_ENABLE_TIMEOUT,
            c_TIMEOUT_CYCLES => c_TIMEOUT_CYCLES,
            c_TX_FIFO_DEPTH => c_TX_FIFO_DEPTH,
            c_RX_FIFO_DEPTH => c_RX_FIFO_DEPTH
        )
        port map (
            i_clk => i_clk,
            i_reset => w_reset,

            i_cmd_write_en => w_spi_cmd_write_en,
            i_cmd_data => w_spi_cmd_data,
            o_cmd_fifo_full => w_cmd_fifo_full,
            o_cmd_fifo_empty => w_cmd_fifo_empty,

            i_start_transaction => w_spi_start_transaction,

            i_rx_read_en => w_spi_rx_read_en,
            o_rx_data => w_spi_rx_data,
            o_rx_fifo_full => w_spi_rx_fifo_full,
            o_rx_fifo_empty => w_spi_rx_fifo_empty,

            o_sck => o_spi_sck,
            o_ss => o_spi_ss,
            o_mosi => o_spi_mosi,
            i_miso => i_spi_miso,

            o_busy => w_spi_busy,
            o_done => w_spi_done,
            o_error => w_spi_error,
            o_error_code => w_spi_error_code,
            o_rx_frame_ready => w_spi_rx_frame_ready,

            i_clear_status => w_clear_status,
            o_done_sticky => w_spi_done_sticky,
            o_error_sticky => w_spi_error_sticky,
            o_error_code_sticky => w_spi_error_code_sticky,
            o_rx_frame_ready_sticky => w_spi_rx_frame_ready_sticky,
            o_master_rx_overrun_sticky => w_spi_master_rx_overrun_sticky
        );

    ----------------------
    -- SPI-to-UART Bridge
    u_spi_to_uart : entity work.spi_to_uart
        generic map (
            c_DATA_WIDTH => c_DATA_WIDTH,
            c_START_BYTE => c_START_BYTE,
            c_FRAME_BUFFER_WIDTH => c_FRAME_BUFFER_WIDTH
        )
        port map (
            i_clk => i_clk,
            i_reset => w_reset,

            i_spi_rx_frame_ready => w_spi_rx_frame_ready,
            i_spi_rx_fifo_empty  => w_spi_rx_fifo_empty,
            i_spi_rx_data => w_spi_rx_data,
            o_spi_rx_read_en => w_spi_rx_read_en,

            i_uart_read_en => w_uart_tx_read_en,
            o_uart_buffer_empty => w_uart_tx_buffer_empty,
            o_uart_data => w_uart_tx_data,

            i_clear_status => w_clear_status,
            o_buffered_frame_count => w_buffered_frame_count,
            o_frame_buffer_overflow_sticky => w_frame_buffer_overflow_sticky,
            o_rx_underflow_sticky => w_rx_underflow_sticky
        );


    -- UART Transmitter
    u_uart_tx : entity work.tx_frame_writer
        generic map (
            c_WIDTH => c_DATA_WIDTH,
            c_UART_BAUD => c_UART_BAUD,
            c_CLK_FREQ => c_CLK_FREQ
        )
        port map (
            i_clk => i_clk,
            i_reset => w_reset,
            i_buffer_empty => w_uart_tx_buffer_empty,
            i_data => w_uart_tx_data,

            o_read_en => w_uart_tx_read_en,
            o_tx_port => o_uart_tx
        );

end Behavioral;
