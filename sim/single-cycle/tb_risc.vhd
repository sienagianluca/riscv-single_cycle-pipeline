library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use std.env.finish;

entity tb_riscv_single_cycle_rv32 is
end entity tb_riscv_single_cycle_rv32;

architecture sim of tb_riscv_single_cycle_rv32 is
    constant CLK_PERIOD : time := 10 ns;
    constant FIBONACCI_RESULT_ADDR : std_logic_vector(31 downto 0) := x"00000010";
    constant FIBONACCI_RESULT : std_logic_vector(31 downto 0) := x"00000037";

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal store_valid : std_logic;
    signal store_addr  : std_logic_vector(31 downto 0);
    signal store_data  : std_logic_vector(31 downto 0);
begin
    clk <= not clk after CLK_PERIOD / 2;

    uut : entity work.riscv_single_cycle_rv32
        port map (
            clk => clk,
            rst => rst,
            pc_obs => open,
            instr_obs => open,
            store_valid_obs => store_valid,
            store_addr_obs => store_addr,
            store_data_obs => store_data
        );

    stim_proc : process
    begin
        wait for 3 * CLK_PERIOD;
        rst <= '0';

        -- Cycle one is the first rising edge with reset deasserted.
        for cycle in 1 to 100 loop
            wait until rising_edge(clk);
            if store_valid = '1' then
                assert store_addr = FIBONACCI_RESULT_ADDR
                    report "Unexpected single-cycle store address 0x" & to_hstring(store_addr)
                    severity failure;
                assert store_data = FIBONACCI_RESULT
                    report "Wrong single-cycle Fibonacci result 0x" & to_hstring(store_data)
                    severity failure;
                report "PASS single-cycle cycles=" & integer'image(cycle)
                    & " result=" & integer'image(to_integer(unsigned(store_data)));
                finish;
                wait;
            end if;
        end loop;

        assert false report "Timed out waiting for the single-cycle Fibonacci store" severity failure;
        finish;
        wait;
    end process stim_proc;
end architecture sim;
