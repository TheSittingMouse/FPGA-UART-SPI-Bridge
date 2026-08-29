library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity spi_controller is
    Generic (
        constant c_DATA_WIDTH       : positive := 8;
        constant c_MAIN_CLK_FREQ    : positive := 100_000_000;
        constant c_SPI_FREQ         : positive := 1_000_000;
        constant c_CPOL             : std_logic := '1';
        constant c_CPHA             : std_logic := '1';

        constant c_START_BYTE       : std_logic_vector(7 downto 0) := x"7E";
        constant c_MAX_FRAME_LENGTH : natural := 255;
        constant c_ENABLE_TIMEOUT   : boolean := true;
        constant c_TIMEOUT_CYCLES   : natural := 100000;

        -- TX FIFO must hold: START + LENGTH + TX_PAYLOAD bytes.
        constant c_TX_FIFO_DEPTH    : natural := 512;
        -- RX FIFO must hold: START + LENGTH + RX_PAYLOAD bytes.
        constant c_RX_FIFO_DEPTH    : natural := 512
    );
    Port (
        ----------------------
        -- Clock / Reset
        i_clk   : in std_logic;
        i_reset : in std_logic;
        ----------------------

        ----------------------
        -- External Command Input Interface
        -- External logic writes complete frames into this FIFO:
        -- START_BYTE, LENGTH, TX_PAYLOAD_0, ..., TX_PAYLOAD_N-1
        i_cmd_write_en   : in std_logic;
        i_cmd_data       : in std_logic_vector(c_DATA_WIDTH-1 downto 0);
        o_cmd_fifo_full  : out std_logic;
        o_cmd_fifo_empty : out std_logic;
        ----------------------

        ----------------------
        -- Transaction Control
        -- Pulse this after a complete command frame has been written into
        -- the command FIFO. The pulse is edge-detected and ignored while busy.
        i_start_transaction : in std_logic;
        ----------------------

        ----------------------
        -- External Response Output Interface
        i_rx_read_en    : in std_logic;
        o_rx_data       : out std_logic_vector(c_DATA_WIDTH-1 downto 0);
        o_rx_fifo_full  : out std_logic;
        o_rx_fifo_empty : out std_logic;
        ----------------------

        ----------------------
        -- SPI Pins
        o_sck  : out std_logic;
        o_ss   : out std_logic;
        o_mosi : out std_logic;
        i_miso : in  std_logic;
        ----------------------

        ----------------------
        -- Live Status Pulses / Flags
        o_busy           : out std_logic;
        o_done           : out std_logic;
        o_error          : out std_logic;
        o_error_code     : out std_logic_vector(3 downto 0);
        o_rx_frame_ready : out std_logic;
        ----------------------

        ----------------------
        -- Sticky Debug Status
        -- i_clear_status clears only these sticky/debug registers.
        -- It does not reset the FIFOs, SPI master, or transaction engine.
        i_clear_status              : in std_logic;
        o_done_sticky               : out std_logic;
        o_error_sticky              : out std_logic;
        o_error_code_sticky         : out std_logic_vector(3 downto 0);
        o_rx_frame_ready_sticky     : out std_logic;
        o_master_rx_overrun_sticky  : out std_logic
        ----------------------
    );
end spi_controller;

architecture Behavioral of spi_controller is

    subtype t_data_word is std_logic_vector(c_DATA_WIDTH-1 downto 0);
    subtype t_error_code is std_logic_vector(3 downto 0);

    constant C_ERR_NONE : t_error_code := x"0";

    ----------------------
    -- Command TX FIFO wires
    signal w_cmd_fifo_read_en  : std_logic := '0';
    signal w_cmd_fifo_write_en : std_logic := '0';
    signal w_cmd_fifo_data     : t_data_word := (others => '0');
    signal w_cmd_fifo_full     : std_logic := '0';
    signal w_cmd_fifo_empty    : std_logic := '1';
    ----------------------

    ----------------------
    -- Response RX FIFO wires
    signal w_rx_fifo_read_en  : std_logic := '0';
    signal w_rx_fifo_write_en : std_logic := '0';
    signal w_rx_fifo_wr_data  : t_data_word := (others => '0');
    signal w_rx_fifo_rd_data  : t_data_word := (others => '0');
    signal w_rx_fifo_full     : std_logic := '0';
    signal w_rx_fifo_empty    : std_logic := '1';
    ----------------------

    ----------------------
    -- Transaction engine <-> SPI master wires
    signal w_master_tx_data        : t_data_word := (others => '0');
    signal w_master_tx_valid       : std_logic := '0';
    signal w_master_tx_ready       : std_logic := '0';

    signal w_master_rx_data        : t_data_word := (others => '0');
    signal w_master_rx_ready       : std_logic := '0';
    signal w_master_rx_valid       : std_logic := '0';

    signal w_master_tx_buffer_full : std_logic := '0';
    signal w_master_busy           : std_logic := '0';
    signal w_master_rx_overrun     : std_logic := '0';
    ----------------------

    ----------------------
    -- Transaction engine status wires
    signal w_engine_busy           : std_logic := '0';
    signal w_engine_done           : std_logic := '0';
    signal w_engine_error          : std_logic := '0';
    signal w_engine_error_code     : t_error_code := C_ERR_NONE;
    signal w_engine_rx_frame_ready : std_logic := '0';
    ----------------------

    ----------------------
    -- Start pulse / guard
    signal r_start_transaction_d : std_logic := '0';
    signal w_start_pulse         : std_logic := '0';
    signal w_start_accepted      : std_logic := '0';
    ----------------------

    ----------------------
    -- Sticky registers
    signal r_done_sticky              : std_logic := '0';
    signal r_error_sticky             : std_logic := '0';
    signal r_error_code_sticky        : t_error_code := C_ERR_NONE;
    signal r_rx_frame_ready_sticky    : std_logic := '0';
    signal r_master_rx_overrun_sticky : std_logic := '0';
    ----------------------

begin

    assert c_DATA_WIDTH = 8
        report "spi_controller currently supports byte-oriented c_DATA_WIDTH = 8 only"
        severity failure;

    assert c_MAX_FRAME_LENGTH > 0 and c_MAX_FRAME_LENGTH <= 255
        report "c_MAX_FRAME_LENGTH must be in the range 1 to 255"
        severity failure;

    assert c_TX_FIFO_DEPTH >= c_MAX_FRAME_LENGTH + 2
        report "c_TX_FIFO_DEPTH must be at least c_MAX_FRAME_LENGTH + 2"
        severity failure;

    assert c_RX_FIFO_DEPTH >= c_MAX_FRAME_LENGTH + 2
        report "c_RX_FIFO_DEPTH must be at least c_MAX_FRAME_LENGTH"
        severity failure;

    ----------------------
    -- External-facing assignments
    o_cmd_fifo_full  <= w_cmd_fifo_full;
    o_cmd_fifo_empty <= w_cmd_fifo_empty;

    o_rx_data       <= w_rx_fifo_rd_data;
    o_rx_fifo_full  <= w_rx_fifo_full;
    o_rx_fifo_empty <= w_rx_fifo_empty;

    -- Top-level busy is the combined controller/master activity flag.
    o_busy <= w_engine_busy or w_master_busy;

    o_done           <= w_engine_done;
    o_error          <= w_engine_error;
    o_error_code     <= w_engine_error_code;
    o_rx_frame_ready <= w_engine_rx_frame_ready;

    o_done_sticky              <= r_done_sticky;
    o_error_sticky             <= r_error_sticky;
    o_error_code_sticky        <= r_error_code_sticky;
    o_rx_frame_ready_sticky    <= r_rx_frame_ready_sticky;
    o_master_rx_overrun_sticky <= r_master_rx_overrun_sticky;
    ----------------------

    ----------------------
    -- Small safety gates around the external FIFO interfaces.
    -- External logic should already obey full/empty, but these gates prevent
    -- accidental overflow writes and empty reads from disturbing the FIFOs.
    w_cmd_fifo_write_en <= i_cmd_write_en and not w_cmd_fifo_full;
    w_rx_fifo_read_en   <= i_rx_read_en and not w_rx_fifo_empty;
    ----------------------

    ----------------------
    -- Start pulse generation.
    -- A held-high start input should produce only one internal start pulse.
    w_start_pulse    <= i_start_transaction and not r_start_transaction_d;
    w_start_accepted <= w_start_pulse and not (w_engine_busy or w_master_busy);
    ----------------------

    p_START_EDGE : process(i_clk)
    begin
        if rising_edge(i_clk) then
            if i_reset = '1' then
                r_start_transaction_d <= '0';
            else
                r_start_transaction_d <= i_start_transaction;
            end if;
        end if;
    end process p_START_EDGE;

    p_STICKY_STATUS : process(i_clk)
    begin
        if rising_edge(i_clk) then
            if i_reset = '1' then
                r_done_sticky <= '0';
                r_error_sticky <= '0';
                r_error_code_sticky <= C_ERR_NONE;
                r_rx_frame_ready_sticky <= '0';
                r_master_rx_overrun_sticky <= '0';

            elsif i_clear_status = '1' then
                r_done_sticky <= '0';
                r_error_sticky <= '0';
                r_error_code_sticky <= C_ERR_NONE;
                r_rx_frame_ready_sticky <= '0';
                r_master_rx_overrun_sticky <= '0';

            else
                -- Capture current transaction events.
                if w_engine_done = '1' then
                    r_done_sticky <= '1';
                end if;

                if w_engine_rx_frame_ready = '1' then
                    r_rx_frame_ready_sticky <= '1';
                end if;

                if w_engine_error = '1' then
                    r_error_sticky <= '1';
                    r_error_code_sticky <= w_engine_error_code;
                end if;

                if w_master_rx_overrun = '1' then
                    r_master_rx_overrun_sticky <= '1';
                end if;

                -- Starting a new accepted frame clears old success indicators,
                -- but it intentionally does not clear old error indicators.
                if w_start_accepted = '1' then
                    r_done_sticky <= '0';
                    r_rx_frame_ready_sticky <= '0';
                end if;
            end if;
        end if;
    end process p_STICKY_STATUS;

    ----------------------
    -- Command FIFO
    u_cmd_fifo : entity work.fifo_queue
        generic map (
            c_WIDTH => c_DATA_WIDTH,
            c_DEPTH => c_TX_FIFO_DEPTH
        )
        port map (
            i_clk        => i_clk,
            i_read_en    => w_cmd_fifo_read_en,
            i_write_en   => w_cmd_fifo_write_en,
            i_write_data => i_cmd_data,
            i_reset      => i_reset,

            o_read_data   => w_cmd_fifo_data,
            o_queue_full  => w_cmd_fifo_full,
            o_queue_empty => w_cmd_fifo_empty
        );

    ----------------------
    -- Response FIFO
    u_rx_fifo : entity work.fifo_queue
        generic map (
            c_WIDTH => c_DATA_WIDTH,
            c_DEPTH => c_RX_FIFO_DEPTH
        )
        port map (
            i_clk        => i_clk,
            i_read_en    => w_rx_fifo_read_en,
            i_write_en   => w_rx_fifo_write_en,
            i_write_data => w_rx_fifo_wr_data,
            i_reset      => i_reset,

            o_read_data   => w_rx_fifo_rd_data,
            o_queue_full  => w_rx_fifo_full,
            o_queue_empty => w_rx_fifo_empty
        );

    ----------------------
    -- Transaction Engine
    u_transaction_engine : entity work.spi_transaction_engine
        generic map (
            c_DATA_WIDTH       => c_DATA_WIDTH,
            c_START_BYTE       => c_START_BYTE,
            c_MAX_FRAME_LENGTH => c_MAX_FRAME_LENGTH,
            c_ENABLE_TIMEOUT   => c_ENABLE_TIMEOUT,
            c_TIMEOUT_CYCLES   => c_TIMEOUT_CYCLES
        )
        port map (
            i_clk => i_clk,
            i_rst => i_reset,

            -- TX command FIFO
            i_tx_frame_ready  => w_start_accepted,
            i_tx_fifo_empty   => w_cmd_fifo_empty,
            o_tx_fifo_read_en => w_cmd_fifo_read_en,
            i_tx_fifo_data    => w_cmd_fifo_data,

            -- RX response FIFO
            o_rx_frame_ready   => w_engine_rx_frame_ready,
            i_rx_fifo_full     => w_rx_fifo_full,
            o_rx_fifo_write_en => w_rx_fifo_write_en,
            o_rx_fifo_data     => w_rx_fifo_wr_data,

            -- SPI master control
            o_master_tx_data        => w_master_tx_data,
            o_master_tx_valid       => w_master_tx_valid,
            i_master_tx_ready       => w_master_tx_ready,

            i_master_rx_data        => w_master_rx_data,
            i_master_rx_ready       => w_master_rx_ready,
            o_master_rx_valid       => w_master_rx_valid,

            i_master_tx_buffer_full => w_master_tx_buffer_full,
            i_master_busy           => w_master_busy,
            i_master_rx_overrun     => w_master_rx_overrun,

            -- Status
            o_busy       => w_engine_busy,
            o_done       => w_engine_done,
            o_error      => w_engine_error,
            o_error_code => w_engine_error_code
        );

    ----------------------
    -- SPI Master
    u_spi_master : entity work.spi_master
        generic map (
            c_WIDTH         => c_DATA_WIDTH,
            c_MAIN_CLK_FREQ => c_MAIN_CLK_FREQ,
            c_SPI_FREQ      => c_SPI_FREQ,
            c_CPOL          => c_CPOL,
            c_CPHA          => c_CPHA
        )
        port map (
            i_clk => i_clk,
            i_rst => i_reset,

            i_tx_data => w_master_tx_data,
            o_rx_data => w_master_rx_data,

            o_sck  => o_sck,
            o_ss   => o_ss,
            o_mosi => o_mosi,
            i_miso => i_miso,

            i_tx_valid => w_master_tx_valid,
            o_tx_ready => w_master_tx_ready,

            i_rx_valid => w_master_rx_valid,
            o_rx_ready => w_master_rx_ready,

            o_tx_buffer_full => w_master_tx_buffer_full,
            o_busy           => w_master_busy,

            o_rx_overrun => w_master_rx_overrun
        );

end Behavioral;
