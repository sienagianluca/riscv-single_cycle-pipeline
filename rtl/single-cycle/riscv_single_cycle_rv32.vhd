library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

-- Interfaccia esterna della CPU
entity riscv_single_cycle_rv32 is
    generic (
        IMEM_WORDS : natural := 1024; -- dimensione instruction memory in parole (4 byte)
        DMEM_WORDS : natural := 1024 -- dimensione data memory in parole (4 byte)
    );
    port (
        clk       : in  std_logic;
        rst       : in  std_logic;   -- rst sincrono, attivo alto

        -- observability
        pc_obs    : out std_logic_vector(31 downto 0); -- uscita per osservare il valore del PC ad ogni ciclo
        instr_obs : out std_logic_vector(31 downto 0); -- uscita per osservare il valore dell'istruzione corrente

        -- Store trace sampled on the same rising edge as the RAM write.
        store_valid_obs : out std_logic := '0';
        store_addr_obs  : out std_logic_vector(31 downto 0) := (others => '0');
        store_data_obs  : out std_logic_vector(31 downto 0) := (others => '0')
    );
end entity riscv_single_cycle_rv32;

architecture rtl of riscv_single_cycle_rv32 is

    ----------------------------------------------------------------------------
    -- Stateful storage
    ----------------------------------------------------------------------------
    type reg_file_t is array (31 downto 0) of std_logic_vector(31 downto 0); --Il register file ha 32 registri a 32 bit ciascuno.
    type imem_t     is array (0 to IMEM_WORDS - 1) of std_logic_vector(31 downto 0);  -- La instruction memory è un array di parole (4 byte) a 32 bit ciascuna.
    type dmem_t     is array (0 to DMEM_WORDS - 1) of std_logic_vector(31 downto 0);  -- Il data memory è un array di parole (4 byte) a 32 bit ciascuna.

    -- Il PC è un registro a 32 bit, serve a tenere traccia dell'indirizzo dell'istruzione corrente. Inizializzato a 0, quindi la CPU parte dal instruction memory[0].
    signal PC       : std_logic_vector(31 downto 0) := (others => '0');
    
    signal reg_file : reg_file_t := (others => (others => '0'));  -- Il register file è inizializzato a zero.

    ----------------------------------------------------------------------------
    -- Fibonacci Test Program
    ----------------------------------------------------------------------------
    -- Questa è la ROM delle istruzioni. Contiene un programma RISC-V codificato in esadecimale. 
    -- Il programma fa Fibonacci, quindi la CPU non “sa” direttamente cos’è Fibonacci, ma la CPU sa solo eseguire le istruzioni (lw, sw, add...).
    signal instr_memory : imem_t := (
        0  => x"00002083",   -- lw  x1,  0(x0)       ; x1 <- F(0) = 0
        1  => x"00402103",   -- lw  x2,  4(x0)       ; x2 <- F(1) = 1
        2  => x"00802183",   -- lw  x3,  8(x0)       ; x3 <- N = 10
        3  => x"00C02203",   -- lw  x4, 12(x0)       ; x4 <- 1
        -- loop:
        4  => x"00018C63",   -- beq x3, x0, done     ; se x3 == 0 vai a done
        5  => x"002082B3",   -- add x5, x1, x2       ; x5 = x1 + x2
        6  => x"000160B3",   -- or  x1, x2, x0       ; x1 = x2
        7  => x"0002E133",   -- or  x2, x5, x0       ; x2 = x5
        8  => x"404181B3",   -- sub x3, x3, x4       ; x3 = x3 - 1
        9  => x"FE0006E3",   -- beq x0, x0, loop     ; salto incondizionato
        -- done:
        10 => x"00102823",   -- sw  x1, 16(x0)       ; M[16] <- F(N) , l'inidirizzo è byte-addressed, ma la data memory è word-addressed, quindi 16byte/4 = 4word
        -- halt:
        11 => x"00000063",   -- beq x0, x0, halt     ; loop infinito
        others => x"00000000"
    );

    
    -- Questa è la RAM dei dati. Contiene i valori iniziali di F(0), F(1), N e decremento.
    ----------------------------------------------------------------------------   
    -- Slot word memoria dati:
    -- 0 -> indirizzo byte 0, word 0 -> F(0)=0
    -- 1 -> indirizzo byte 4, word 1 -> F(1)=1
    -- 2 -> indirizzo byte 8, word 2 -> N=10
    -- 3 -> indirizzo byte 12, word 3 -> decremento = 1
    -- 4 -> indirizzo byte 16, word 4 -> risultato finale F(N) scritto in data_memory[4] da sw all'istruzione 10
    ----------------------------------------------------------------------------

    constant DATA_MEMORY_INIT : dmem_t := (
    0      => x"00000000", -- F(0) = 0
    1      => x"00000001", -- F(1) = 1
    2      => x"0000000A",  -- N = 10
    3      => x"00000001", -- decremento = 1
    others => x"00000000"
);

signal data_memory : dmem_t := DATA_MEMORY_INIT;

    ----------------------------------------------------------------------------
    -- Instruction fields
    ----------------------------------------------------------------------------
    signal instruction : std_logic_vector(31 downto 0);

    signal opcode    : std_logic_vector(6 downto 0); --dice il tipo di istruzione (lw, sw, add, beq...)
    signal rd        : std_logic_vector(4 downto 0); --specifica il registro di destinazione per le istruzioni che scrivono nel register file (lw, add, sub, or...)
    signal funct3    : std_logic_vector(2 downto 0); --specifica l'operazione ALU per le istruzioni R-type (add, sub, or...) e per beq
    signal rs1       : std_logic_vector(4 downto 0); -- specifica il primo registro sorgente per le istruzioni che leggono dal register file (lw, sw, add, sub, or..., beq)
    signal rs2       : std_logic_vector(4 downto 0); -- specifica il secondo registro sorgente per le istruzioni che leggono dal register file (sw, add, sub, or..., beq)
    signal funct7_b5 : std_logic; -- specifica il bit 5 di funct7, usato per distinguere add da sub nelle istruzioni R-type (add ha funct7_b5=0, sub ha funct7_b5=1)


    ----------------------------------------------------------------------------
    -- Control Unit outputs
    ----------------------------------------------------------------------------
    signal ALUSrc_s   : std_logic; -- se '1', il secondo operando ALU è un immediato, altrimenti è un registro
    signal MemtoReg_s : std_logic; -- se '1', il dato da scrivere nel register file viene dalla data memory, altrimenti viene dall'ALU
    signal RegWrite_s : std_logic; -- se '1', scrive nel register file, altrimenti no
    signal MemRead_s  : std_logic; -- se '1', legge dalla data memory, altrimenti no
    signal MemWrite_s : std_logic; -- se '1', scrive nella data memory, altrimenti no
    signal Branch_s   : std_logic; -- se '1', esegue un salto condizionato
    signal ALUOp_s    : std_logic_vector(1 downto 0); -- controlla l'operazione ALU (dice alla ALU control che operazione deve fare)

    ----------------------------------------------------------------------------
    -- ALU control output:
    -- 0001 = OR
    -- 0010 = ADD  
    -- 0110 = SUB
    ----------------------------------------------------------------------------
    signal ALU_ctrl_s : std_logic_vector(3 downto 0);

    ----------------------------------------------------------------------------
    -- Datapath signals
    ----------------------------------------------------------------------------
    signal read_data1      : std_logic_vector(31 downto 0); -- contenuto del registro rs1 letto dal register file
    signal read_data2      : std_logic_vector(31 downto 0); -- contenuto del registro rs2 letto dal register file
    signal alu_operand_b   : std_logic_vector(31 downto 0); -- secondo operando ALU (secondo ingresso dopo il mux)
    signal alu_result      : std_logic_vector(31 downto 0); -- risultato ALU 
    signal mem_read_data   : std_logic_vector(31 downto 0); -- dato letto dalla data memory 
    signal write_back_data : std_logic_vector(31 downto 0); -- dato finale da scrivere nel register file

    ----------------------------------------------------------------------------
    -- Immediate signals
    ----------------------------------------------------------------------------
    signal imm_i        : std_logic_vector(31 downto 0);  --usato da lw
    signal imm_s        : std_logic_vector(31 downto 0);  --usato da sw
    signal imm_b        : std_logic_vector(31 downto 0);  --usato da beq
    signal imm_selected : std_logic_vector(31 downto 0);  --immediato selezionato dal mux in base all'OPCODE

    ----------------------------------------------------------------------------
    -- PC signals
    ----------------------------------------------------------------------------
    signal pc_plus_4 : std_logic_vector(31 downto 0); -- PC + 4 (istruzione successiva)
    signal pc_branch : std_logic_vector(31 downto 0); -- PC + offset di branch (calcolato da ALU)
    signal pc_next   : std_logic_vector(31 downto 0); -- prossimo valore del PC (pc_plus_4 o pc_branch)
    ----------------------------------------------------------------------------
    -- ALU flags
    ----------------------------------------------------------------------------
    signal zero_s : std_logic; -- flag zero prodotto dall'ALU, usato per decidere se prendere o no il branch
                               -- Per la beq l'ALU fa: read_data1 - read_data2 = 0 => zero_s = 1 => branch preso
    ----------------------------------------------------------------------------
    -- Memory indexes
    ----------------------------------------------------------------------------
    signal imem_index : integer range 0 to IMEM_WORDS - 1; -- indice per accedere alla instruction memory
    signal dmem_index : integer range 0 to DMEM_WORDS - 1; -- indice per accedere alla data memory

begin

    ----------------------------------------------------------------------------
    -- Observability outputs
    -- serve per vedere in simulazione il valore del PC e dell'istruzione corrente ad ogni ciclo
    ----------------------------------------------------------------------------
    pc_obs    <= PC;
    instr_obs <= instruction;
    store_valid_obs <= MemWrite_s when rst = '0' else '0';
    store_addr_obs  <= alu_result;
    store_data_obs  <= read_data2;

    ----------------------------------------------------------------------------
    -- Instruction fetch
    
    -- Il PC è byte-addressed ==> cresce di 4 per ogni istruzione (32 bit = 4 byte)
    -- La instruction memory è word-addressed ==> ogni indirizzo corrisponde a una parola (4 byte)
    -- Per questo si usa in VHDL PC(31 downto 2) ,perchè togliendo i 2 bit meno significativi si ottiene PC / 4.
    ----------------------------------------------------------------------------
    imem_index <= to_integer(unsigned(PC(31 downto 2))) mod IMEM_WORDS;

    instruction <= instr_memory(imem_index);

    ----------------------------------------------------------------------------
    -- Instruction decode
    -- Si estraggono i campi dell'istruzione (opcode, rd, funct3, rs1, rs2, funct7_b5) che servono per il controllo e per il datapath.
    ----------------------------------------------------------------------------
    opcode    <= instruction(6 downto 0); -- opcode è sempre nei 7 bit meno significativi dell'istruzione
    rd        <= instruction(11 downto 7);  
    funct3    <= instruction(14 downto 12); -- è instruction(30) perchè per distinguere add da sub basta quel bit
    rs1       <= instruction(19 downto 15);   
    rs2       <= instruction(24 downto 20);
    funct7_b5 <= instruction(30);

    
    ----------------------------------------------------------------------------
    -- Immediate generation
    -- Serve per l'estensione a 32 bit degli immediati, che sono codificati in modo diverso a seconda del formato dell'istruzione (I-type, S-type, B-type).
    ----------------------------------------------------------------------------

    -- I-type immediate: usato da lw
    imm_i <= std_logic_vector(
                 resize(
                     signed(instruction(31 downto 20)),
                     32
                 )
             );

    -- S-type immediate: usato da sw
    -- Nel formato S-type l'immediato è diviso in due parti, quindi viene ricostruito con la concatenazione
    imm_s <= std_logic_vector(
             resize(
                 signed(std_logic_vector'(instruction(31 downto 25) & instruction(11 downto 7))),
                 32
             )
         );

    -- B-type immediate: usato da beq
    -- Formato:
    -- imm[12]   = instruction[31]
    -- imm[11]   = instruction[7]
    -- imm[10:5] = instruction[30:25]
    -- imm[4:1]  = instruction[11:8]
    -- imm[0]    = 0
imm_b <= std_logic_vector(
             resize(
                 signed(std_logic_vector'(
                     instruction(31) &
                     instruction(7) &
                     instruction(30 downto 25) &
                     instruction(11 downto 8) &
                     '0'  -- imm[0] = 0 perché gli indirizzi sono byte-addressed, ma la CPU è word-addressed, quindi gli offset di branch devono essere multipli di 4, cioè l'ultimo bit dell'immediato deve essere 0
                 )),
                 32
             )
         );

----------------------------------------------------------------------------
-- Register file read
-- In RISC-V il registro x0 deve valere sempre zero.
----------------------------------------------------------------------------
read_data1 <= (others => '0') when rs1 = "00000" else
              reg_file(to_integer(unsigned(rs1)));

read_data2 <= (others => '0') when rs2 = "00000" else
              reg_file(to_integer(unsigned(rs2)));

    ----------------------------------------------------------------------------
    -- Immediate selection
    -- sceglie quale immediato usare in base all'opcode dell'istruzione, poi imm_selected viene usato come input del mux per l'ALU
    ----------------------------------------------------------------------------
    with opcode select
        imm_selected <= imm_i when "0000011",  -- lw, usa immediato I-type
                        imm_s when "0100011",  -- sw, usa immediato S-type
                        imm_b when "1100011",  -- beq, usa immediato B-type
                        (others => '0') when others;

    ----------------------------------------------------------------------------
    -- MAIN CONTROL UNIT
    -- Processo combinatorio 
    --Guarda l'OPCODE dell'istruzione e decide i segnali di controllo per il datapath (quindi decide quali parti della CPU utilizzare).
    ----------------------------------------------------------------------------
    main_control_unit : process(all)
    begin

        -- default
        ALUSrc_s   <= '0';
        MemtoReg_s <= '0';
        RegWrite_s <= '0';
        MemRead_s  <= '0';
        MemWrite_s <= '0';
        Branch_s   <= '0';
        ALUOp_s    <= "00";

        case opcode is

            --------------------------------------------------------------------
            -- Caso lw. opcode = 0000011
            
            -- indirizzo = registraso base + immediato
            -- dato = data_memory[indirizzo]
            -- rd = dato
            --------------------------------------------------------------------
            when "0000011" =>
                ALUSrc_s   <= '1';   -- secondo operando ALU = immediato
                MemtoReg_s <= '1';   -- write-back da memoria (nel registro scrivo il dato letto dalla memoria)
                RegWrite_s <= '1';   -- scrive nel register file (scrive il dato letto dalla memoria nel registro rd)
                MemRead_s  <= '1';   -- legge data memory 
                MemWrite_s <= '0';   -- non scrive data memory
                Branch_s   <= '0';   -- non è un salto
                ALUOp_s    <= "00";  -- ALU fa ADD per calcolare indirizzo

            
                --------------------------------------------------------------------
            -- Caso sw. opcode = 0100011
            -- indirizzo = registraso base + immediato
            -- data_memory[indirizzo] = rs2 (dato da scrivere nella memoria è il contenuto del registro rs2)
            --------------------------------------------------------------------
            when "0100011" =>
                ALUSrc_s   <= '1';   -- secondo operando ALU = immediato
                MemtoReg_s <= '0';   -- non serve write-back perchè sw non scrive nel register file
                RegWrite_s <= '0';   -- non scrive nel register file
                MemRead_s  <= '0';   -- non legge data memory
                MemWrite_s <= '1';   -- scrive nella data memory (RAM)
                Branch_s   <= '0';   -- non è un salto
                ALUOp_s    <= "00";  -- ALU fa ADD per calcolare indirizzo

           
                --------------------------------------------------------------------
            -- Caso R-type: add, sub, or. opcode = 0110011
            -- operazione ALU decisa da funct3 (e da funct7_b5 per distinguere add da sub)
            --------------------------------------------------------------------
            when "0110011" =>
                ALUSrc_s   <= '0';   -- secondo operando ALU = read_data2 (registro rs2)
                MemtoReg_s <= '0';   -- write-back da ALU (nel registro scrivo il risultato ALU)
                RegWrite_s <= '1';   -- scrive nel register file (scrive il risultato ALU nel registro rd)
                MemRead_s  <= '0';   -- non legge data memory
                MemWrite_s <= '0';   -- non scrive nella data memory
                Branch_s   <= '0';   -- non è un salto
                ALUOp_s    <= "10";  -- operazione decisa da funct3/funct7

            
                --------------------------------------------------------------------
            -- CASO beq. opcode = 1100011
            -- se rs1 = rs2 ==> PC = PC + imm_b, altrimenti PC = PC + 4.
            -- Per verificare se rs1 = rs2, l'ALU fa: read_data1 - read_data2, se risultato = 0 => zero_s = 1 => branch preso
            --------------------------------------------------------------------
            when "1100011" =>
                ALUSrc_s   <= '0';   -- confronto tra due registri
                MemtoReg_s <= '0';   -- non serve write-back perchè beq non scrive nel register file
                RegWrite_s <= '0';   -- non scrive nel register file
                MemRead_s  <= '0';   -- non legge data memory
                MemWrite_s <= '0';   -- non scrive nella data memory
                Branch_s   <= '1';   -- abilita branch
                ALUOp_s    <= "01";  -- ALU fa SUB per confronto

            --------------------------------------------------------------------
            -- istruzione non supportata
            --------------------------------------------------------------------
            when others =>
                ALUSrc_s   <= '0'; 
                MemtoReg_s <= '0';
                RegWrite_s <= '0';
                MemRead_s  <= '0';
                MemWrite_s <= '0';
                Branch_s   <= '0';
                ALUOp_s    <= "00"; -- default: ALU fa ADD

        end case;

    end process main_control_unit;

    ----------------------------------------------------------------------------
    -- ALU CONTROL UNIT
    -- Processo combinatorio
    -- Guarda ALUOp_s (deciso dalla main control unit) e funct3/funct7  per decidere quale operazione deve fare la ALU (ADD, SUB, OR)
    ----------------------------------------------------------------------------
    alu_control_unit : process(all)
    begin

        -- default: ADD
        ALU_ctrl_s <= "0010";

        case ALUOp_s is

            --------------------------------------------------------------------
            -- ADD usato da lw / sw  (per sommare base address + offset)
            --------------------------------------------------------------------
            when "00" =>
                ALU_ctrl_s <= "0010"; -- ADD

            --------------------------------------------------------------------
            -- SUB usato da beq (per fare sottrazione: se risultato = 0, allora branch preso)
            --------------------------------------------------------------------
            when "01" =>
                ALU_ctrl_s <= "0110"; -- SUB

            
            --------------------------------------------------------------------
            -- CASO R-type
            --------------------------------------------------------------------
            when "10" =>

                case funct3 is

                    ------------------------------------------------------------
                    -- add-sub: funct3 = 000
                    ------------------------------------------------------------
                    when "000" =>
                        if funct7_b5 = '1' then
                            ALU_ctrl_s <= "0110"; -- SUB
                        else
                            ALU_ctrl_s <= "0010"; -- ADD
                        end if;

                    ------------------------------------------------------------
                    -- or: funct3 = 110
                    ------------------------------------------------------------
                    when "110" =>
                        ALU_ctrl_s <= "0001"; -- OR

                    ------------------------------------------------------------
                    -- non supportato
                    ------------------------------------------------------------
                    when others =>
                        ALU_ctrl_s <= "0010"; -- ADD default

                end case;

            when others =>
                ALU_ctrl_s <= "0010"; -- ADD default

        end case;

    end process alu_control_unit;

    
    ----------------------------------------------------------------------------
    -- ALU input mux
    -- è il mux sul secondo ingresso dell'ALU, che sceglie se far entrare un registro (read_data2) o un immediato (imm_selected) in base al segnale ALUSrc_s deciso dalla main control unit.
    ----------------------------------------------------------------------------
    alu_operand_b <= imm_selected when ALUSrc_s = '1' else read_data2;

    ----------------------------------------------------------------------------
    -- ALU
    -- Processo combinatorio
    -- Calcola il risultato dell'operazione ALU (ADD, SUB, OR) in base al segnale ALU_ctrl_s deciso dalla ALU control unit.
    -- questo blocco esegue l'operazione vera (flag zero_s = 1 <=> risultato ALU = 0)
    ----------------------------------------------------------------------------
    alu_process : process(all)
        variable a_v : signed(31 downto 0);
        variable b_v : signed(31 downto 0);
        variable y_v : std_logic_vector(31 downto 0);
    begin

        a_v := signed(read_data1);
        b_v := signed(alu_operand_b);

        y_v := (others => '0');

        case ALU_ctrl_s is

            --------------------------------------------------------------------
            -- OR
            --------------------------------------------------------------------
            when "0001" =>
                y_v := read_data1 or alu_operand_b;

            --------------------------------------------------------------------
            -- ADD
            --------------------------------------------------------------------
            when "0010" =>
                y_v := std_logic_vector(a_v + b_v);

            --------------------------------------------------------------------
            -- SUB
            --------------------------------------------------------------------
            when "0110" =>
                y_v := std_logic_vector(a_v - b_v);

            --------------------------------------------------------------------
            -- default
            --------------------------------------------------------------------
            when others =>
                y_v := (others => '0');

        end case;

        alu_result <= y_v;

        if y_v = x"00000000" then
            zero_s <= '1';
        else
            zero_s <= '0';
        end if;

    end process alu_process;

    ----------------------------------------------------------------------------
    -- Data memory access (lettura memoria)
    -- La ALU produce un indirizzo byte-addressed.
    -- La data memory è word-addressed.
    -- Quindi si usa alu_result(31 downto 2), cioè indirizzo / 4.
    ----------------------------------------------------------------------------
    dmem_index <= to_integer(unsigned(alu_result(31 downto 2))) mod DMEM_WORDS;  --il mod DMEM_WORDS serve per evitare out of bounds se l'indirizzo supera la dimensione della memoria

    mem_read_data <= data_memory(dmem_index) when MemRead_s = '1' else
                     (others => '0');

    ----------------------------------------------------------------------------
    -- Write-back mux
    -- decide se scrivere nel register file il dato letto dalla memoria (mem_read_data) o il risultato ALU (alu_result) in base al segnale MemtoReg_s deciso dalla main control unit.
    -- per sw e beq non importa cosa vale, perchè RegWrite_s = 0, quindi non si scrive nulla nel register file.
    ----------------------------------------------------------------------------
    write_back_data <= mem_read_data when MemtoReg_s = '1' else
                       alu_result;

    ----------------------------------------------------------------------------
    -- PC update logic
    ----------------------------------------------------------------------------
    pc_plus_4 <= std_logic_vector(unsigned(PC) + 4);

    pc_branch <= std_logic_vector(unsigned(PC) + unsigned(imm_b)); 
    --in realtà imm_b può rappresentare un numero negativo, ma per questa CPU va bene anche unsigned perchè la somma funziona lo stesso (se imm_b è negativo, allora PC + imm_b = PC - |imm_b|)

    -- mux per scegliere se fare il branch o andare all'istruzione successiva. Il branch viene preso se Branch_s = 1 (istruzione di salto) e zero_s = 1 (condizione salto verificata ==> rs1 = rs2).
    pc_next <= pc_branch when Branch_s = '1' and zero_s = '1' else
               pc_plus_4;

    
               
    ----------------------------------------------------------------------------
    -- Sequential process
    -- Aggiorna PC, register file e data memory
    ----------------------------------------------------------------------------
    sequential_process : process(clk)
    begin
        if rising_edge(clk) then

            if rst = '1' then

                PC       <= (others => '0');
                reg_file <= (others => (others => '0'));
                data_memory <= DATA_MEMORY_INIT; -- resetta la data memory ai valori iniziali

            else

                ----------------------------------------------------------------
                -- Aggiornamento PC
                ----------------------------------------------------------------
                PC <= pc_next;

                ----------------------------------------------------------------
                -- Write-back nel register file
                -- In RISC-V x0 deve restare sempre zero.
                ----------------------------------------------------------------
                if RegWrite_s = '1' then
                    if rd /= "00000" then
                        reg_file(to_integer(unsigned(rd))) <= write_back_data;
                    end if;
                end if;

                reg_file(0) <= (others => '0');

                ----------------------------------------------------------------
                -- Scrittura nella data memory
                ----------------------------------------------------------------
                if MemWrite_s = '1' then
                    data_memory(dmem_index) <= read_data2;
                end if;

            end if;

        end if;
    end process sequential_process;

end architecture rtl;