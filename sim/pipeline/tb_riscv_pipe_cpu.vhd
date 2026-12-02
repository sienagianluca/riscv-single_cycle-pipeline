library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

entity tb_riscv_pipe_cpu is
end entity tb_riscv_pipe_cpu;

architecture sim of tb_riscv_pipe_cpu is
    constant CLK_PERIOD : time := 10 ns;
    constant MAX_CYCLES : positive := 200;
    constant RESULT_ADDRESS : std_logic_vector(31 downto 0) := x"00000010";
    constant EXPECTED_RESULT : std_logic_vector(31 downto 0) := x"00000037";

    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';

    signal pc_obs          : std_logic_vector(31 downto 0);
    signal instr_obs       : std_logic_vector(31 downto 0);
    signal store_valid_obs : std_logic;
    signal store_addr_obs  : std_logic_vector(31 downto 0);
    signal store_data_obs  : std_logic_vector(31 downto 0);
    signal reg31_obs       : std_logic_vector(31 downto 0);
begin
    clk <= not clk after CLK_PERIOD / 2;

    uut : entity work.riscv_pipe_cpu
        generic map (
            INSTR_MEM_DEPTH => 1024,
            DATA_MEM_DEPTH  => 1024
        )
        port map (
            clk             => clk,
            reset           => reset,
            pc_obs          => pc_obs,
            instr_obs       => instr_obs,
            store_valid_obs => store_valid_obs,
            store_addr_obs  => store_addr_obs,
            store_data_obs  => store_data_obs,
            reg31_obs       => reg31_obs
        );

    stim_proc : process
        variable result_cycle : natural := 0;
    begin
        wait for 3 * CLK_PERIOD;
        reset <= '0';

        -- Count from the first active rising edge and sample each accepted store.
        for cycle in 1 to MAX_CYCLES loop
            wait until rising_edge(clk);
            if store_valid_obs = '1' then
                assert result_cycle = 0
                    report "Pipeline produced more than one store" severity failure;
                assert store_addr_obs = RESULT_ADDRESS
                    report "Pipeline stored to the wrong byte address" severity failure;
                assert store_data_obs = EXPECTED_RESULT
                    report "Pipeline stored the wrong Fibonacci result" severity failure;
                result_cycle := cycle;
            end if;
        end loop;

        assert result_cycle /= 0
            report "Pipeline timed out waiting for the Fibonacci store" severity failure;
        assert reg31_obs = x"00000005"
            report "Pipeline ADDI writeback to x31 did not produce 5" severity failure;
        report "PASS pipeline cycles=" & integer'image(result_cycle) & " result=55" severity note;
        finish;
    end process;
end architecture sim;
