library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- DVI/HDMI TMDS 8b/10b encoder (2-stage pipeline).
-- Implements the transition-minimization + DC-balancing algorithm from the
-- DVI 1.0 specification (section 3.2.2 / "Encode" pseudo-code).
--
--   stage 1 : transition minimization -> q_m, and the q_m disparity (diff)
--   stage 2 : DC balancing using the running disparity feedback (cnt)
--
-- The pipeline keeps de/ctrl travelling alongside the data, so the latency
-- (2 pixel clocks) is identical on every channel and HSYNC/VSYNC stay aligned
-- with the active pixels.  Splitting the work across two stages keeps the
-- pixel-clock path short enough for 720p (74.25 MHz).
--
-- During active video (de='1') the 8-bit colour is encoded; during blanking
-- (de='0') one of four control tokens is emitted, selected by ctrl=(c1,c0).
-- For the blue channel c0=HSYNC, c1=VSYNC; green/red use "00".
entity tmds_encoder is
  port (
    clk  : in  std_logic;                     -- pixel clock
    de   : in  std_logic;                     -- data enable (active video)
    ctrl : in  std_logic_vector(1 downto 0);  -- (c1, c0) during blanking
    din  : in  std_logic_vector(7 downto 0);  -- pixel colour (one channel)
    dout : out std_logic_vector(9 downto 0)   -- TMDS encoded word (bit0 first)
  );
end entity tmds_encoder;

architecture rtl of tmds_encoder is

  -- count the '1' bits in a vector
  function ones(v : std_logic_vector) return integer is
    variable n : integer := 0;
  begin
    for i in v'range loop
      if v(i) = '1' then
        n := n + 1;
      end if;
    end loop;
    return n;
  end function;

  -- stage-1 -> stage-2 pipeline registers
  signal qm_r   : std_logic_vector(8 downto 0);
  signal diff_r : integer range -8 to 8;       -- ones - zeros of qm(7..0)
  signal de_r   : std_logic;
  signal ctrl_r : std_logic_vector(1 downto 0);

begin

  ---------------------------------------------------------------------------
  -- Stage 1: minimise transitions (choose XOR or XNOR chain)
  ---------------------------------------------------------------------------
  stage1 : process(clk)
    variable n1d : integer range 0 to 8;
    variable qm  : std_logic_vector(8 downto 0);
  begin
    if rising_edge(clk) then
      n1d := ones(din);
      if (n1d > 4) or (n1d = 4 and din(0) = '0') then
        qm(0) := din(0);
        for i in 1 to 7 loop
          qm(i) := qm(i-1) xnor din(i);
        end loop;
        qm(8) := '0';
      else
        qm(0) := din(0);
        for i in 1 to 7 loop
          qm(i) := qm(i-1) xor din(i);
        end loop;
        qm(8) := '1';
      end if;

      qm_r   <= qm;
      diff_r <= 2 * ones(qm(7 downto 0)) - 8;   -- n1 - n0
      de_r   <= de;
      ctrl_r <= ctrl;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- Stage 2: DC balancing (running disparity 'cnt' is the only feedback)
  ---------------------------------------------------------------------------
  stage2 : process(clk)
    variable cnt  : integer range -16 to 15 := 0;
    variable diff : integer range -8 to 8;
    variable qm8  : std_logic;
  begin
    if rising_edge(clk) then
      diff := diff_r;
      qm8  := qm_r(8);

      if de_r = '1' then
        if cnt = 0 or diff = 0 then
          dout(9) <= not qm8;
          dout(8) <= qm8;
          if qm8 = '1' then
            dout(7 downto 0) <= qm_r(7 downto 0);
            cnt := cnt + diff;
          else
            dout(7 downto 0) <= not qm_r(7 downto 0);
            cnt := cnt - diff;
          end if;
        elsif (cnt > 0 and diff > 0) or (cnt < 0 and diff < 0) then
          dout(9) <= '1';
          dout(8) <= qm8;
          dout(7 downto 0) <= not qm_r(7 downto 0);
          if qm8 = '1' then
            cnt := cnt + 2 - diff;
          else
            cnt := cnt - diff;
          end if;
        else
          dout(9) <= '0';
          dout(8) <= qm8;
          dout(7 downto 0) <= qm_r(7 downto 0);
          if qm8 = '1' then
            cnt := cnt + diff;
          else
            cnt := cnt - 2 + diff;
          end if;
        end if;
      else
        -- Control tokens (DVI 1.0). Written MSB..LSB; bit0 is sent first.
        case ctrl_r is
          when "00"   => dout <= "1101010100";
          when "01"   => dout <= "0010101011";
          when "10"   => dout <= "0101010100";
          when others => dout <= "1010101011";
        end case;
        cnt := 0;
      end if;
    end if;
  end process;

end architecture rtl;
