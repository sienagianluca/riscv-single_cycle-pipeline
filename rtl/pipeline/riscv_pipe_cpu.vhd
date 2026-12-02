-- RISC-V Pipelined CPU in VHDL
-- Pipeline didattica a 5 stadi:
-- IF  = Instruction Fetch
-- ID  = Instruction Decode / Register Read
-- EX  = Execute / ALU / Branch
-- MEM = Data Memory Access
-- WB  = Write Back
--
-- Hazard gestiti:
-- 1) Forwarding EX/MEM -> EX
-- 2) Forwarding MEM/WB -> EX
-- 3) Stall per load-use immediato
-- 4) Flush per branch preso
--
-- Programma: Fibonacci N = 10
-- Risultati attesi:
-- data_memory(4) = 0x00000037
-- reg_file(31)   = 0x00000005

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity riscv_pipe_cpu is
    generic (
        INSTR_MEM_DEPTH : integer := 1024;
        DATA_MEM_DEPTH  : integer := 1024
    );
    port ( 
        clk       : in  std_logic;
        reset     : in  std_logic;

        -- Osservabilità: istruzione e PC nello stadio IF (solo ed esclusivamente per lo stadio IF)
        instr_obs : out std_logic_vector(31 downto 0);
        pc_obs    : out std_logic_vector(31 downto 0);

        -- Testbench taps. The store is accepted on the next rising edge.
        store_valid_obs : out std_logic := '0';
        store_addr_obs  : out std_logic_vector(31 downto 0) := (others => '0');
        store_data_obs  : out std_logic_vector(31 downto 0) := (others => '0');
        reg31_obs       : out std_logic_vector(31 downto 0) := (others => '0')
    );
end riscv_pipe_cpu;

architecture Behavioral of riscv_pipe_cpu is

    ----------------------------------------------------------------------------
    -- Tipi
    ----------------------------------------------------------------------------
    type reg_t       is array (0 to 31) of std_logic_vector(31 downto 0);
    type istr_mem_t  is array (0 to INSTR_MEM_DEPTH - 1) of std_logic_vector(31 downto 0);
    type data_mem_t  is array (0 to DATA_MEM_DEPTH  - 1) of std_logic_vector(31 downto 0);

    ----------------------------------------------------------------------------
    -- Costanti
    ----------------------------------------------------------------------------
    constant NOP_INSTR : std_logic_vector(31 downto 0) := x"00000013"; 
    -- addi x0, x0, 0

    ----------------------------------------------------------------------------
    -- Opcode RISC-V usati
    ----------------------------------------------------------------------------
    constant OP_RTYPE  : std_logic_vector(6 downto 0) := "0110011"; -- add, sub, and, or
    constant OP_STORE  : std_logic_vector(6 downto 0) := "0100011"; -- sw
    constant OP_LOAD   : std_logic_vector(6 downto 0) := "0000011"; -- lw
    constant OP_BRANCH : std_logic_vector(6 downto 0) := "1100011"; -- beq
    constant OP_IMM    : std_logic_vector(6 downto 0) := "0010011"; -- addi, andi, ori

    ----------------------------------------------------------------------------
    -- funct3
    ----------------------------------------------------------------------------
    constant F3_ADD_SUB : std_logic_vector(2 downto 0) := "000";
    constant F3_AND     : std_logic_vector(2 downto 0) := "111";
    constant F3_OR      : std_logic_vector(2 downto 0) := "110";

    ----------------------------------------------------------------------------
    -- Register file
    ----------------------------------------------------------------------------
    signal reg_file : reg_t := (others => (others => '0'));

    ----------------------------------------------------------------------------
    -- Instruction memory: programma Fibonacci
    ----------------------------------------------------------------------------
    signal instr_memory : istr_mem_t := (
        0  => x"00002083",   -- lw   x1,  0(x0)        ; x1 <- F(0) = 0
        1  => x"00402103",   -- lw   x2,  4(x0)        ; x2 <- F(1) = 1
        2  => x"00802183",   -- lw   x3,  8(x0)        ; x3 <- N = 10
        3  => x"00C02203",   -- lw   x4, 12(x0)        ; x4 <- 1

        -- loop:
        4  => x"00018C63",   -- beq  x3, x0, done
        5  => x"002082B3",   -- add  x5, x1, x2
        6  => x"000160B3",   -- or   x1, x2, x0
        7  => x"0002E133",   -- or   x2, x5, x0
        8  => x"404181B3",   -- sub  x3, x3, x4
        9  => x"FE0006E3",   -- beq  x0, x0, loop

        -- done:
        10 => x"00102823",   -- sw   x1, 16(x0)

        -- test I-type:
        11 => x"00500F93",   -- addi x31, x0, 5

        -- halt:
        12 => x"00000063",   -- beq  x0, x0, halt

        others => x"00000000"
    );

    ----------------------------------------------------------------------------
    -- Data memory
    ----------------------------------------------------------------------------
    constant DATA_MEMORY_INIT : data_mem_t := (
        0      => x"00000000",   -- F(0)
        1      => x"00000001",   -- F(1)
        2      => x"0000000A",   -- N = 10
        3      => x"00000001",   -- decremento
        others => x"00000000"
    );

    signal data_memory : data_mem_t := DATA_MEMORY_INIT;

    ----------------------------------------------------------------------------
    -- IF stage
    ----------------------------------------------------------------------------
    signal PC_F        : std_logic_vector(31 downto 0) := (others => '0');
    signal PC_plus4_F  : std_logic_vector(31 downto 0);
    signal instr_F     : std_logic_vector(31 downto 0);
    signal instr_index : integer range 0 to INSTR_MEM_DEPTH - 1;

    ----------------------------------------------------------------------------
    -- IF/ID pipeline register
    ----------------------------------------------------------------------------
    signal IF_ID_PC       : std_logic_vector(31 downto 0) := (others => '0');
    signal IF_ID_PC_plus4 : std_logic_vector(31 downto 0) := (others => '0');
    signal IF_ID_instr    : std_logic_vector(31 downto 0) := NOP_INSTR;

    ----------------------------------------------------------------------------
    -- ID stage: campi istruzione
    ----------------------------------------------------------------------------
    signal opcode_D    : std_logic_vector(6 downto 0);
    signal rd_D        : std_logic_vector(4 downto 0);
    signal funct3_D    : std_logic_vector(2 downto 0);
    signal rs1_D       : std_logic_vector(4 downto 0);
    signal rs2_D       : std_logic_vector(4 downto 0);
    signal funct7_b5_D : std_logic;

    signal read_data1_D : std_logic_vector(31 downto 0);
    signal read_data2_D : std_logic_vector(31 downto 0);
    signal imm_D        : std_logic_vector(31 downto 0);

    ----------------------------------------------------------------------------
    -- ID stage: controllo
    ----------------------------------------------------------------------------
    signal ALUsrc_D    : std_logic;
    signal MemtoReg_D  : std_logic;
    signal RegWrite_D  : std_logic;
    signal MemRead_D   : std_logic;
    signal MemWrite_D  : std_logic;
    signal Branch_D    : std_logic;
    signal ALU_ctrl_D  : std_logic_vector(3 downto 0);
    signal uses_rs2_D  : std_logic;

    ----------------------------------------------------------------------------
    -- ID/EX pipeline register
    ----------------------------------------------------------------------------
    signal ID_EX_PC          : std_logic_vector(31 downto 0) := (others => '0');
    signal ID_EX_PC_plus4    : std_logic_vector(31 downto 0) := (others => '0');
    signal ID_EX_read_data1  : std_logic_vector(31 downto 0) := (others => '0');
    signal ID_EX_read_data2  : std_logic_vector(31 downto 0) := (others => '0');
    signal ID_EX_imm         : std_logic_vector(31 downto 0) := (others => '0');

    signal ID_EX_rs1         : std_logic_vector(4 downto 0) := (others => '0');
    signal ID_EX_rs2         : std_logic_vector(4 downto 0) := (others => '0');
    signal ID_EX_rd          : std_logic_vector(4 downto 0) := (others => '0');

    signal ID_EX_ALUsrc      : std_logic := '0';
    signal ID_EX_MemtoReg    : std_logic := '0';
    signal ID_EX_RegWrite    : std_logic := '0';
    signal ID_EX_MemRead     : std_logic := '0';
    signal ID_EX_MemWrite    : std_logic := '0';
    signal ID_EX_Branch      : std_logic := '0';
    signal ID_EX_ALU_ctrl    : std_logic_vector(3 downto 0) := "0010";

    ----------------------------------------------------------------------------
    -- EX stage
    ----------------------------------------------------------------------------
    signal forwardA_E       : std_logic_vector(31 downto 0);
    signal forwardB_E       : std_logic_vector(31 downto 0);
    signal alu_operandB_E   : std_logic_vector(31 downto 0);
    signal ALU_result_E     : std_logic_vector(31 downto 0);
    signal Zero_E           : std_logic;
    signal branch_target_E  : std_logic_vector(31 downto 0);
    signal branch_taken_E   : std_logic;

    ----------------------------------------------------------------------------
    -- EX/MEM pipeline register
    ----------------------------------------------------------------------------
    signal EX_MEM_ALU_result    : std_logic_vector(31 downto 0) := (others => '0');
    signal EX_MEM_write_data    : std_logic_vector(31 downto 0) := (others => '0');
    signal EX_MEM_rd            : std_logic_vector(4 downto 0)  := (others => '0');
    signal EX_MEM_branch_target : std_logic_vector(31 downto 0) := (others => '0');
    signal EX_MEM_branch_taken  : std_logic := '0';

    signal EX_MEM_MemtoReg      : std_logic := '0';
    signal EX_MEM_RegWrite      : std_logic := '0';
    signal EX_MEM_MemRead       : std_logic := '0';
    signal EX_MEM_MemWrite      : std_logic := '0';
    signal EX_MEM_Branch        : std_logic := '0';

    ----------------------------------------------------------------------------
    -- MEM stage
    ----------------------------------------------------------------------------
    signal data_index_M     : integer range 0 to DATA_MEM_DEPTH - 1;
    signal mem_read_data_M  : std_logic_vector(31 downto 0);

    ----------------------------------------------------------------------------
    -- MEM/WB pipeline register
    ----------------------------------------------------------------------------
    signal MEM_WB_mem_read_data : std_logic_vector(31 downto 0) := (others => '0');
    signal MEM_WB_ALU_result    : std_logic_vector(31 downto 0) := (others => '0');
    signal MEM_WB_rd            : std_logic_vector(4 downto 0)  := (others => '0');

    signal MEM_WB_MemtoReg      : std_logic := '0';
    signal MEM_WB_RegWrite      : std_logic := '0';

    ----------------------------------------------------------------------------
    -- WB stage
    ----------------------------------------------------------------------------
    signal WB_data_W : std_logic_vector(31 downto 0);

    ----------------------------------------------------------------------------
    -- Hazard detection
    ----------------------------------------------------------------------------
    signal load_use_stall : std_logic;

begin

    ----------------------------------------------------------------------------
    -- Uscite osservabili
    ----------------------------------------------------------------------------
    instr_obs <= instr_F;
    pc_obs    <= PC_F;

    store_valid_obs <= EX_MEM_MemWrite and not reset;
    store_addr_obs  <= EX_MEM_ALU_result;
    store_data_obs  <= EX_MEM_write_data;
    reg31_obs       <= reg_file(31);

    ----------------------------------------------------------------------------
    -- IF stage
    ----------------------------------------------------------------------------
    instr_index <= to_integer(unsigned(PC_F(31 downto 2))) mod INSTR_MEM_DEPTH;
    instr_F     <= instr_memory(instr_index);
    PC_plus4_F  <= std_logic_vector(unsigned(PC_F) + 4);

    ----------------------------------------------------------------------------
    -- ID stage: estrazione campi da IF_ID_instr
    ----------------------------------------------------------------------------
    opcode_D    <= IF_ID_instr(6 downto 0);
    rd_D        <= IF_ID_instr(11 downto 7);
    funct3_D    <= IF_ID_instr(14 downto 12);
    rs1_D       <= IF_ID_instr(19 downto 15);
    rs2_D       <= IF_ID_instr(24 downto 20);
    funct7_b5_D <= IF_ID_instr(30);

    ----------------------------------------------------------------------------
    -- Register file read combinatorio
    ----------------------------------------------------------------------------
    -- ID/EX samples on the same edge that WB updates the register file.
    -- Pass that WB value directly to decode when the register addresses match.
    read_data1_D <= (others => '0') when rs1_D = "00000" else
                    WB_data_W when MEM_WB_RegWrite = '1' and MEM_WB_rd = rs1_D else
                    reg_file(to_integer(unsigned(rs1_D)));

    read_data2_D <= (others => '0') when rs2_D = "00000" else
                    WB_data_W when MEM_WB_RegWrite = '1' and MEM_WB_rd = rs2_D else
                    reg_file(to_integer(unsigned(rs2_D)));

    ----------------------------------------------------------------------------
    -- ID stage: control unit + immediate generator + ALU control
    ----------------------------------------------------------------------------
    decode_proc : process(all)
        variable v_ALUsrc    : std_logic;
        variable v_MemtoReg  : std_logic;
        variable v_RegWrite  : std_logic;
        variable v_MemRead   : std_logic;
        variable v_MemWrite  : std_logic;
        variable v_Branch    : std_logic;
        variable v_ALUOp     : std_logic_vector(1 downto 0);
        variable v_ALU_ctrl  : std_logic_vector(3 downto 0);
        variable v_imm       : std_logic_vector(31 downto 0);
        variable v_uses_rs2  : std_logic;
    begin
        ------------------------------------------------------------------------
        -- Default
        ------------------------------------------------------------------------
        v_ALUsrc   := '0';
        v_MemtoReg := '0';
        v_RegWrite := '0';
        v_MemRead  := '0';
        v_MemWrite := '0';
        v_Branch   := '0';
        v_ALUOp    := "00";
        v_ALU_ctrl := "0010";
        v_imm      := (others => '0');
        v_uses_rs2 := '0';

        ------------------------------------------------------------------------
        -- Main control
        ------------------------------------------------------------------------
        case opcode_D is

            when OP_RTYPE =>
                v_ALUsrc   := '0';
                v_MemtoReg := '0';
                v_RegWrite := '1';
                v_MemRead  := '0';
                v_MemWrite := '0';
                v_Branch   := '0';
                v_ALUOp    := "10";
                v_uses_rs2 := '1';

            when OP_LOAD =>
                v_ALUsrc   := '1';
                v_MemtoReg := '1';
                v_RegWrite := '1';
                v_MemRead  := '1';
                v_MemWrite := '0';
                v_Branch   := '0';
                v_ALUOp    := "00";
                v_uses_rs2 := '0';

            when OP_STORE =>
                v_ALUsrc   := '1';
                v_MemtoReg := '0';
                v_RegWrite := '0';
                v_MemRead  := '0';
                v_MemWrite := '1';
                v_Branch   := '0';
                v_ALUOp    := "00";
                v_uses_rs2 := '1';

            when OP_BRANCH =>
                v_ALUsrc   := '0';
                v_MemtoReg := '0';
                v_RegWrite := '0';
                v_MemRead  := '0';
                v_MemWrite := '0';
                v_Branch   := '1';
                v_ALUOp    := "01";
                v_uses_rs2 := '1';

            when OP_IMM =>
                v_ALUsrc   := '1';
                v_MemtoReg := '0';
                v_RegWrite := '1';
                v_MemRead  := '0';
                v_MemWrite := '0';
                v_Branch   := '0';
                v_ALUOp    := "11";
                v_uses_rs2 := '0';

            when others =>
                null;

        end case;

        ------------------------------------------------------------------------
        -- Immediate generator
        ------------------------------------------------------------------------
        case opcode_D is

            when OP_LOAD | OP_IMM =>
                v_imm(11 downto 0)  := IF_ID_instr(31 downto 20);
                v_imm(31 downto 12) := (others => IF_ID_instr(31));

            when OP_STORE =>
                v_imm(11 downto 5)  := IF_ID_instr(31 downto 25);
                v_imm(4 downto 0)   := IF_ID_instr(11 downto 7);
                v_imm(31 downto 12) := (others => IF_ID_instr(31));

            when OP_BRANCH =>
                v_imm(12)           := IF_ID_instr(31);
                v_imm(11)           := IF_ID_instr(7);
                v_imm(10 downto 5)  := IF_ID_instr(30 downto 25);
                v_imm(4 downto 1)   := IF_ID_instr(11 downto 8);
                v_imm(0)            := '0';
                v_imm(31 downto 13) := (others => IF_ID_instr(31));

            when others =>
                v_imm := (others => '0');

        end case;

        ------------------------------------------------------------------------
        -- ALU control
        ------------------------------------------------------------------------
        case v_ALUOp is

            when "00" =>
                v_ALU_ctrl := "0010"; -- ADD per lw/sw

            when "01" =>
                v_ALU_ctrl := "0110"; -- SUB per beq

            when "10" =>
                case funct3_D is
                    when F3_ADD_SUB =>
                        if funct7_b5_D = '1' then
                            v_ALU_ctrl := "0110"; -- SUB
                        else
                            v_ALU_ctrl := "0010"; -- ADD
                        end if;

                    when F3_AND =>
                        v_ALU_ctrl := "0000"; -- AND

                    when F3_OR =>
                        v_ALU_ctrl := "0001"; -- OR

                    when others =>
                        v_ALU_ctrl := "0010";
                end case;

            when "11" =>
                case funct3_D is
                    when F3_ADD_SUB =>
                        v_ALU_ctrl := "0010"; -- ADDI

                    when F3_AND =>
                        v_ALU_ctrl := "0000"; -- ANDI

                    when F3_OR =>
                        v_ALU_ctrl := "0001"; -- ORI

                    when others =>
                        v_ALU_ctrl := "0010";
                end case;

            when others =>
                v_ALU_ctrl := "0010";

        end case;

        ------------------------------------------------------------------------
        -- Uscite decode
        ------------------------------------------------------------------------
        ALUsrc_D    <= v_ALUsrc;
        MemtoReg_D  <= v_MemtoReg;
        RegWrite_D  <= v_RegWrite;
        MemRead_D   <= v_MemRead;
        MemWrite_D  <= v_MemWrite;
        Branch_D    <= v_Branch;
        ALU_ctrl_D  <= v_ALU_ctrl;
        imm_D       <= v_imm;
        uses_rs2_D  <= v_uses_rs2;

    end process decode_proc;

    ----------------------------------------------------------------------------
    -- Hazard detection: load-use immediato
    ----------------------------------------------------------------------------
    load_use_stall <= '1' when
        ID_EX_MemRead = '1' and
        ID_EX_rd /= "00000" and
        (
            ID_EX_rd = rs1_D or
            (uses_rs2_D = '1' and ID_EX_rd = rs2_D)
        )
        else '0';

    ----------------------------------------------------------------------------
    -- WB stage
    ----------------------------------------------------------------------------
    WB_data_W <= MEM_WB_mem_read_data when MEM_WB_MemtoReg = '1' else
                 MEM_WB_ALU_result;

    ----------------------------------------------------------------------------
    -- EX stage: forwarding
    ----------------------------------------------------------------------------
    forwarding_proc : process(all)
        variable v_forwardA : std_logic_vector(31 downto 0);
        variable v_forwardB : std_logic_vector(31 downto 0);
    begin
        v_forwardA := ID_EX_read_data1;
        v_forwardB := ID_EX_read_data2;

        ------------------------------------------------------------------------
        -- Forwarding da EX/MEM
        -- Valido per risultati ALU.
        -- Per le load, il dato non è ancora disponibile in EX/MEM.
        ------------------------------------------------------------------------
        if EX_MEM_RegWrite = '1' and EX_MEM_rd /= "00000" and EX_MEM_MemtoReg = '0' then
            if EX_MEM_rd = ID_EX_rs1 then
                v_forwardA := EX_MEM_ALU_result;
            end if;

            if EX_MEM_rd = ID_EX_rs2 then
                v_forwardB := EX_MEM_ALU_result;
            end if;
        end if;

        ------------------------------------------------------------------------
        -- Forwarding da MEM/WB
        ------------------------------------------------------------------------
        if MEM_WB_RegWrite = '1' and MEM_WB_rd /= "00000" then
            if not (EX_MEM_RegWrite = '1' and EX_MEM_rd /= "00000" and
                    EX_MEM_MemtoReg = '0' and EX_MEM_rd = ID_EX_rs1) then
                if MEM_WB_rd = ID_EX_rs1 then
                    v_forwardA := WB_data_W;
                end if;
            end if;

            if not (EX_MEM_RegWrite = '1' and EX_MEM_rd /= "00000" and
                    EX_MEM_MemtoReg = '0' and EX_MEM_rd = ID_EX_rs2) then
                if MEM_WB_rd = ID_EX_rs2 then
                    v_forwardB := WB_data_W;
                end if;
            end if;
        end if;

        forwardA_E <= v_forwardA;
        forwardB_E <= v_forwardB;

    end process forwarding_proc;

    ----------------------------------------------------------------------------
    -- EX stage: ALU e branch
    ----------------------------------------------------------------------------
    ex_proc : process(all)
        variable v_alu_b   : std_logic_vector(31 downto 0);
        variable v_alu_res : std_logic_vector(31 downto 0);
    begin
        ------------------------------------------------------------------------
        -- Mux secondo operando ALU
        ------------------------------------------------------------------------
        if ID_EX_ALUsrc = '1' then
            v_alu_b := ID_EX_imm;
        else
            v_alu_b := forwardB_E;
        end if;

        alu_operandB_E <= v_alu_b;

        ------------------------------------------------------------------------
        -- ALU
        ------------------------------------------------------------------------
        case ID_EX_ALU_ctrl is

            when "0000" =>
                v_alu_res := forwardA_E and v_alu_b;

            when "0001" =>
                v_alu_res := forwardA_E or v_alu_b;

            when "0010" =>
                v_alu_res := std_logic_vector(signed(forwardA_E) + signed(v_alu_b));

            when "0110" =>
                v_alu_res := std_logic_vector(signed(forwardA_E) - signed(v_alu_b));

            when others =>
                v_alu_res := (others => '0');

        end case;

        ALU_result_E <= v_alu_res;

        if v_alu_res = x"00000000" then
            Zero_E <= '1';
        else
            Zero_E <= '0';
        end if;

        ------------------------------------------------------------------------
        -- Branch target
        ------------------------------------------------------------------------
        branch_target_E <= std_logic_vector(signed(ID_EX_PC) + signed(ID_EX_imm));

        ------------------------------------------------------------------------
        -- Branch decision
        ------------------------------------------------------------------------
        branch_taken_E <= ID_EX_Branch and Zero_E;

    end process ex_proc;

    ----------------------------------------------------------------------------
    -- MEM stage
    ----------------------------------------------------------------------------
    data_index_M <= to_integer(unsigned(EX_MEM_ALU_result(31 downto 2))) mod DATA_MEM_DEPTH;

    mem_read_data_M <= data_memory(data_index_M) when EX_MEM_MemRead = '1' else
                       (others => '0');

    ----------------------------------------------------------------------------
    -- Processo sequenziale: PC, pipeline registers, register file, data memory
    ----------------------------------------------------------------------------
    seq_proc : process(clk)
    begin
        if rising_edge(clk) then

            if reset = '1' then

                ----------------------------------------------------------------
                -- Reset sincrono
                ----------------------------------------------------------------
                PC_F        <= (others => '0');
                reg_file    <= (others => (others => '0'));
                data_memory <= DATA_MEMORY_INIT;

                ----------------------------------------------------------------
                -- Flush pipeline registers
                ----------------------------------------------------------------
                IF_ID_PC       <= (others => '0');
                IF_ID_PC_plus4 <= (others => '0');
                IF_ID_instr    <= NOP_INSTR;

                ID_EX_PC          <= (others => '0');
                ID_EX_PC_plus4    <= (others => '0');
                ID_EX_read_data1  <= (others => '0');
                ID_EX_read_data2  <= (others => '0');
                ID_EX_imm         <= (others => '0');
                ID_EX_rs1         <= (others => '0');
                ID_EX_rs2         <= (others => '0');
                ID_EX_rd          <= (others => '0');
                ID_EX_ALUsrc      <= '0';
                ID_EX_MemtoReg    <= '0';
                ID_EX_RegWrite    <= '0';
                ID_EX_MemRead     <= '0';
                ID_EX_MemWrite    <= '0';
                ID_EX_Branch      <= '0';
                ID_EX_ALU_ctrl    <= "0010";

                EX_MEM_ALU_result    <= (others => '0');
                EX_MEM_write_data    <= (others => '0');
                EX_MEM_rd            <= (others => '0');
                EX_MEM_branch_target <= (others => '0');
                EX_MEM_branch_taken  <= '0';
                EX_MEM_MemtoReg      <= '0';
                EX_MEM_RegWrite      <= '0';
                EX_MEM_MemRead       <= '0';
                EX_MEM_MemWrite      <= '0';
                EX_MEM_Branch        <= '0';

                MEM_WB_mem_read_data <= (others => '0');
                MEM_WB_ALU_result    <= (others => '0');
                MEM_WB_rd            <= (others => '0');
                MEM_WB_MemtoReg      <= '0';
                MEM_WB_RegWrite      <= '0';

            else

                ----------------------------------------------------------------
                -- WB: scrittura nel register file
                ----------------------------------------------------------------
                if MEM_WB_RegWrite = '1' and MEM_WB_rd /= "00000" then
                    reg_file(to_integer(unsigned(MEM_WB_rd))) <= WB_data_W;
                end if;

                -- x0 sempre zero
                reg_file(0) <= (others => '0');

                ----------------------------------------------------------------
                -- MEM: scrittura nella data memory
                ----------------------------------------------------------------
                if EX_MEM_MemWrite = '1' then
                    data_memory(data_index_M) <= EX_MEM_write_data;
                end if;

                ----------------------------------------------------------------
                -- MEM/WB pipeline register
                ----------------------------------------------------------------
                MEM_WB_mem_read_data <= mem_read_data_M;
                MEM_WB_ALU_result    <= EX_MEM_ALU_result;
                MEM_WB_rd            <= EX_MEM_rd;
                MEM_WB_MemtoReg      <= EX_MEM_MemtoReg;
                MEM_WB_RegWrite      <= EX_MEM_RegWrite;

                ----------------------------------------------------------------
                -- EX/MEM pipeline register
                ----------------------------------------------------------------
                EX_MEM_ALU_result    <= ALU_result_E;
                EX_MEM_write_data    <= forwardB_E;
                EX_MEM_rd            <= ID_EX_rd;
                EX_MEM_branch_target <= branch_target_E;
                EX_MEM_branch_taken  <= branch_taken_E;

                EX_MEM_MemtoReg      <= ID_EX_MemtoReg;
                EX_MEM_RegWrite      <= ID_EX_RegWrite;
                EX_MEM_MemRead       <= ID_EX_MemRead;
                EX_MEM_MemWrite      <= ID_EX_MemWrite;
                EX_MEM_Branch        <= ID_EX_Branch;

                ----------------------------------------------------------------
                -- IF/ID e ID/EX update con gestione hazard
                ----------------------------------------------------------------
                if branch_taken_E = '1' then

                    ------------------------------------------------------------
                    -- Branch preso:
                    -- aggiorno PC al target e svuoto IF/ID e ID/EX.
                    ------------------------------------------------------------
                    PC_F <= branch_target_E;

                    IF_ID_PC       <= (others => '0');
                    IF_ID_PC_plus4 <= (others => '0');
                    IF_ID_instr    <= NOP_INSTR;

                    ID_EX_PC          <= (others => '0');
                    ID_EX_PC_plus4    <= (others => '0');
                    ID_EX_read_data1  <= (others => '0');
                    ID_EX_read_data2  <= (others => '0');
                    ID_EX_imm         <= (others => '0');
                    ID_EX_rs1         <= (others => '0');
                    ID_EX_rs2         <= (others => '0');
                    ID_EX_rd          <= (others => '0');
                    ID_EX_ALUsrc      <= '0';
                    ID_EX_MemtoReg    <= '0';
                    ID_EX_RegWrite    <= '0';
                    ID_EX_MemRead     <= '0';
                    ID_EX_MemWrite    <= '0';
                    ID_EX_Branch      <= '0';
                    ID_EX_ALU_ctrl    <= "0010";

                elsif load_use_stall = '1' then

                    ------------------------------------------------------------
                    -- Load-use hazard:
                    -- blocco PC e IF/ID, inserisco bolla in ID/EX.
                    ------------------------------------------------------------
                    PC_F <= PC_F;

                    IF_ID_PC       <= IF_ID_PC;
                    IF_ID_PC_plus4 <= IF_ID_PC_plus4;
                    IF_ID_instr    <= IF_ID_instr;

                    ID_EX_PC          <= (others => '0');
                    ID_EX_PC_plus4    <= (others => '0');
                    ID_EX_read_data1  <= (others => '0');
                    ID_EX_read_data2  <= (others => '0');
                    ID_EX_imm         <= (others => '0');
                    ID_EX_rs1         <= (others => '0');
                    ID_EX_rs2         <= (others => '0');
                    ID_EX_rd          <= (others => '0');
                    ID_EX_ALUsrc      <= '0';
                    ID_EX_MemtoReg    <= '0';
                    ID_EX_RegWrite    <= '0';
                    ID_EX_MemRead     <= '0';
                    ID_EX_MemWrite    <= '0';
                    ID_EX_Branch      <= '0';
                    ID_EX_ALU_ctrl    <= "0010";

                else

                    ------------------------------------------------------------
                    -- Caso normale: avanzo PC e pipeline.
                    ------------------------------------------------------------
                    PC_F <= PC_plus4_F;

                    IF_ID_PC       <= PC_F;
                    IF_ID_PC_plus4 <= PC_plus4_F;
                    IF_ID_instr    <= instr_F;

                    ID_EX_PC          <= IF_ID_PC;
                    ID_EX_PC_plus4    <= IF_ID_PC_plus4;
                    ID_EX_read_data1  <= read_data1_D;
                    ID_EX_read_data2  <= read_data2_D;
                    ID_EX_imm         <= imm_D;
                    ID_EX_rs1         <= rs1_D;
                    ID_EX_rs2         <= rs2_D;
                    ID_EX_rd          <= rd_D;

                    ID_EX_ALUsrc      <= ALUsrc_D;
                    ID_EX_MemtoReg    <= MemtoReg_D;
                    ID_EX_RegWrite    <= RegWrite_D;
                    ID_EX_MemRead     <= MemRead_D;
                    ID_EX_MemWrite    <= MemWrite_D;
                    ID_EX_Branch      <= Branch_D;
                    ID_EX_ALU_ctrl    <= ALU_ctrl_D;

                end if;

            end if;

        end if;
    end process seq_proc;

end Behavioral;
