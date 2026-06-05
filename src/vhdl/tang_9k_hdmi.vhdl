library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Tang Nano 9K (Gowin GW1NR-9C) - HDMI/DVI rainbow screen.
--
-- 720p60 (1280x720 @ 60 Hz) DVI output over the on-board HDMI connector.
--   27 MHz  --rPLL-->  371.25 MHz (TMDS serial clock, 5x pixel)
--                       |--CLKDIV/5--> 74.25 MHz (pixel clock)
--   pixel clock drives the video timing + a smooth animated rainbow
--   each RGB channel is TMDS 8b/10b encoded, OSER10-serialised (10:1 DDR)
--   and driven out as a pseudo-differential pair via ELVDS_OBUF.
entity tang_9k_hdmi is
  port (
    clk        : in  std_logic;                     -- 27 MHz oscillator (pin 52)
    resetn     : in  std_logic;                     -- on-board button S1 (pin 4, active low)
    led        : out std_logic_vector(5 downto 0);  -- on-board LEDs (active low)
    -- HDMI / TMDS differential outputs. Both pads of every pair are top-level
    -- ports (the ELVDS_OBUF feeds an OBUF on each). Scalar names ending in
    -- _p/_n are required: the .cst constrains only the _p pin (with the paired
    -- pin after a comma) and the tools derive the matching _n pad by renaming.
    tmds_clk_p : out std_logic;  tmds_clk_n : out std_logic;
    tmds_d0_p  : out std_logic;  tmds_d0_n  : out std_logic;   -- blue
    tmds_d1_p  : out std_logic;  tmds_d1_n  : out std_logic;   -- green
    tmds_d2_p  : out std_logic;  tmds_d2_n  : out std_logic    -- red
  );
end entity tang_9k_hdmi;

architecture rtl of tang_9k_hdmi is

  ----------------------------------------------------------------------------
  -- 720p60 video timing (74.25 MHz pixel clock), positive H/V sync
  ----------------------------------------------------------------------------
  constant H_ACT  : integer := 1280;
  constant H_FP   : integer := 110;
  constant H_SYNC : integer := 40;
  constant H_TOT  : integer := 1650;
  constant V_ACT  : integer := 720;
  constant V_FP   : integer := 5;
  constant V_SYNC : integer := 5;
  constant V_TOT  : integer := 750;

  constant HS_STA : integer := H_ACT + H_FP;            -- 1390
  constant HS_END : integer := H_ACT + H_FP + H_SYNC;   -- 1430
  constant VS_STA : integer := V_ACT + V_FP;            -- 725
  constant VS_END : integer := V_ACT + V_FP + V_SYNC;   -- 730

  constant HUE_MAX : integer := 1536;  -- 6 segments x 256 steps

  ----------------------------------------------------------------------------
  -- Clocks / reset
  ----------------------------------------------------------------------------
  signal serial_clk : std_logic;   -- 371.25 MHz
  signal pixel_clk  : std_logic;   -- 74.25 MHz
  signal pll_lock   : std_logic;
  signal rst        : std_logic;   -- active-high serializer reset

  ----------------------------------------------------------------------------
  -- Video timing / pipeline
  ----------------------------------------------------------------------------
  signal cx    : integer range 0 to H_TOT-1 := 0;
  signal cy    : integer range 0 to V_TOT-1 := 0;
  signal frame : integer range 0 to HUE_MAX-1 := 0;

  signal de0, hs0, vs0 : std_logic;
  signal de1, hs1, vs1 : std_logic;
  signal de2, hs2, vs2 : std_logic;

  signal hue : unsigned(10 downto 0) := (others => '0');
  signal r, g, b : std_logic_vector(7 downto 0) := (others => '0');

  signal ctrl_b : std_logic_vector(1 downto 0);

  signal tmds_r, tmds_g, tmds_b : std_logic_vector(9 downto 0);

  signal ser_r, ser_g, ser_b, ser_c : std_logic;

  -- constant tie-offs for unused PLL dynamic-control inputs
  constant gnd6 : std_logic_vector(5 downto 0) := (others => '0');
  constant gnd4 : std_logic_vector(3 downto 0) := (others => '0');

  ----------------------------------------------------------------------------
  -- Gowin primitives
  ----------------------------------------------------------------------------
  component rPLL
    generic (
      FCLKIN           : string  := "100.0";
      DEVICE           : string  := "GW1N-4";
      DYN_IDIV_SEL     : string  := "false";
      IDIV_SEL         : integer := 0;
      DYN_FBDIV_SEL    : string  := "false";
      FBDIV_SEL        : integer := 0;
      DYN_ODIV_SEL     : string  := "false";
      ODIV_SEL         : integer := 8;
      PSDA_SEL         : string  := "0000";
      DYN_DA_EN        : string  := "false";
      DUTYDA_SEL       : string  := "1000";
      CLKOUT_FT_DIR    : bit     := '1';
      CLKOUTP_FT_DIR   : bit     := '1';
      CLKOUT_DLY_STEP  : integer := 0;
      CLKOUTP_DLY_STEP : integer := 0;
      CLKFB_SEL        : string  := "internal";
      CLKOUT_BYPASS    : string  := "false";
      CLKOUTP_BYPASS   : string  := "false";
      CLKOUTD_BYPASS   : string  := "false";
      DYN_SDIV_SEL     : integer := 2;
      CLKOUTD_SRC      : string  := "CLKOUT";
      CLKOUTD3_SRC     : string  := "CLKOUT"
    );
    port (
      CLKOUT   : out std_logic;
      LOCK     : out std_logic;
      CLKOUTP  : out std_logic;
      CLKOUTD  : out std_logic;
      CLKOUTD3 : out std_logic;
      RESET    : in  std_logic;
      RESET_P  : in  std_logic;
      CLKIN    : in  std_logic;
      CLKFB    : in  std_logic;
      FBDSEL   : in  std_logic_vector(5 downto 0);
      IDSEL    : in  std_logic_vector(5 downto 0);
      ODSEL    : in  std_logic_vector(5 downto 0);
      PSDA     : in  std_logic_vector(3 downto 0);
      DUTYDA   : in  std_logic_vector(3 downto 0);
      FDLY     : in  std_logic_vector(3 downto 0)
    );
  end component;

  component CLKDIV
    generic (
      DIV_MODE : string := "2";
      GSREN    : string := "false"
    );
    port (
      CLKOUT : out std_logic;
      HCLKIN : in  std_logic;
      RESETN : in  std_logic;
      CALIB  : in  std_logic
    );
  end component;

  component OSER10
    generic (
      GSREN : string := "false";
      LSREN : string := "true"
    );
    port (
      Q     : out std_logic;
      D0    : in  std_logic;
      D1    : in  std_logic;
      D2    : in  std_logic;
      D3    : in  std_logic;
      D4    : in  std_logic;
      D5    : in  std_logic;
      D6    : in  std_logic;
      D7    : in  std_logic;
      D8    : in  std_logic;
      D9    : in  std_logic;
      FCLK  : in  std_logic;
      PCLK  : in  std_logic;
      RESET : in  std_logic
    );
  end component;

  component ELVDS_OBUF
    port (
      O  : out std_logic;
      OB : out std_logic;
      I  : in  std_logic
    );
  end component;

begin

  ----------------------------------------------------------------------------
  -- PLL: 27 MHz -> 371.25 MHz   (27 * 55 / 4 = 371.25, VCO = 742.5 MHz)
  ----------------------------------------------------------------------------
  u_pll : rPLL
    generic map (
      FCLKIN    => "27",
      DEVICE    => "GW1NR-9C",
      IDIV_SEL  => 3,    -- /4
      FBDIV_SEL => 54,   -- x55
      ODIV_SEL  => 2
    )
    port map (
      CLKOUT   => serial_clk,
      LOCK     => pll_lock,
      CLKOUTP  => open,
      CLKOUTD  => open,
      CLKOUTD3 => open,
      RESET    => '0',
      RESET_P  => '0',
      CLKIN    => clk,
      CLKFB    => '0',
      FBDSEL   => gnd6,
      IDSEL    => gnd6,
      ODSEL    => gnd6,
      PSDA     => gnd4,
      DUTYDA   => gnd4,
      FDLY     => gnd4
    );

  -- pixel clock = serial clock / 5 = 74.25 MHz
  u_div : CLKDIV
    generic map (DIV_MODE => "5")
    port map (
      CLKOUT => pixel_clk,
      HCLKIN => serial_clk,
      RESETN => pll_lock,
      CALIB  => '0'
    );

  rst <= (not pll_lock) or (not resetn);

  ----------------------------------------------------------------------------
  -- Horizontal / vertical counters + per-frame animation offset
  ----------------------------------------------------------------------------
  counters : process(pixel_clk)
  begin
    if rising_edge(pixel_clk) then
      if rst = '1' then
        cx <= 0; cy <= 0; frame <= 0;
      elsif cx = H_TOT-1 then
        cx <= 0;
        if cy = V_TOT-1 then
          cy <= 0;
          if frame + 4 >= HUE_MAX then
            frame <= frame + 4 - HUE_MAX;
          else
            frame <= frame + 4;
          end if;
        else
          cy <= cy + 1;
        end if;
      else
        cx <= cx + 1;
      end if;
    end if;
  end process;

  -- combinational timing strobes (positive polarity)
  de0 <= '1' when (cx < H_ACT and cy < V_ACT) else '0';
  hs0 <= '1' when (cx >= HS_STA and cx < HS_END) else '0';
  vs0 <= '1' when (cy >= VS_STA and cy < VS_END) else '0';

  -- delay strobes by 2 cycles to align with the (hue->rgb) colour pipeline
  pipe : process(pixel_clk)
  begin
    if rising_edge(pixel_clk) then
      de1 <= de0; hs1 <= hs0; vs1 <= vs0;
      de2 <= de1; hs2 <= hs1; vs2 <= vs1;
    end if;
  end process;

  ----------------------------------------------------------------------------
  -- Rainbow hue: advance 6/5 of a hue step per pixel so that the full
  -- 1536-step colour wheel spans exactly the 1280 active pixels.
  -- 'frame' shifts the start each frame -> the rainbow slowly scrolls.
  ----------------------------------------------------------------------------
  hue_gen : process(pixel_clk)
    variable acc : integer range 0 to 4 := 0;
    variable h   : integer range 0 to 2047 := 0;
  begin
    if rising_edge(pixel_clk) then
      if cx = 0 then
        h   := frame;     -- reset at start of each line
        acc := 0;
      elsif cx < H_ACT then
        if acc = 4 then   -- +6/5: four +1 steps and one +2 step per 5 pixels
          h := h + 2; acc := 0;
        else
          h := h + 1; acc := acc + 1;
        end if;
        if h >= HUE_MAX then
          h := h - HUE_MAX;
        end if;
      end if;
      hue <= to_unsigned(h, hue'length);
    end if;
  end process;

  -- hue -> RGB across a 6-segment colour wheel (registered)
  color_gen : process(pixel_clk)
    variable seg : integer range 0 to 7;
    variable t   : integer range 0 to 255;
  begin
    if rising_edge(pixel_clk) then
      seg := to_integer(hue(10 downto 8));
      t   := to_integer(hue(7 downto 0));
      case seg is
        when 0 =>      r <= x"FF";                                      g <= std_logic_vector(to_unsigned(t, 8));       b <= x"00";
        when 1 =>      r <= std_logic_vector(to_unsigned(255 - t, 8));  g <= x"FF";                                     b <= x"00";
        when 2 =>      r <= x"00";                                      g <= x"FF";                                     b <= std_logic_vector(to_unsigned(t, 8));
        when 3 =>      r <= x"00";                                      g <= std_logic_vector(to_unsigned(255 - t, 8)); b <= x"FF";
        when 4 =>      r <= std_logic_vector(to_unsigned(t, 8));        g <= x"00";                                     b <= x"FF";
        when others => r <= x"FF";                                      g <= x"00";                                     b <= std_logic_vector(to_unsigned(255 - t, 8));
      end case;
    end if;
  end process;

  ----------------------------------------------------------------------------
  -- TMDS encoders (blue carries the H/V sync during blanking)
  ----------------------------------------------------------------------------
  ctrl_b <= vs2 & hs2;

  enc_b : entity work.tmds_encoder
    port map (clk => pixel_clk, de => de2, ctrl => ctrl_b, din => b, dout => tmds_b);
  enc_g : entity work.tmds_encoder
    port map (clk => pixel_clk, de => de2, ctrl => "00", din => g, dout => tmds_g);
  enc_r : entity work.tmds_encoder
    port map (clk => pixel_clk, de => de2, ctrl => "00", din => r, dout => tmds_r);

  ----------------------------------------------------------------------------
  -- 10:1 DDR serialisers (bit0 first), one per channel + the TMDS clock
  ----------------------------------------------------------------------------
  ser_blue : OSER10
    port map (Q => ser_b, FCLK => serial_clk, PCLK => pixel_clk, RESET => rst,
              D0 => tmds_b(0), D1 => tmds_b(1), D2 => tmds_b(2), D3 => tmds_b(3),
              D4 => tmds_b(4), D5 => tmds_b(5), D6 => tmds_b(6), D7 => tmds_b(7),
              D8 => tmds_b(8), D9 => tmds_b(9));

  ser_green : OSER10
    port map (Q => ser_g, FCLK => serial_clk, PCLK => pixel_clk, RESET => rst,
              D0 => tmds_g(0), D1 => tmds_g(1), D2 => tmds_g(2), D3 => tmds_g(3),
              D4 => tmds_g(4), D5 => tmds_g(5), D6 => tmds_g(6), D7 => tmds_g(7),
              D8 => tmds_g(8), D9 => tmds_g(9));

  ser_red : OSER10
    port map (Q => ser_r, FCLK => serial_clk, PCLK => pixel_clk, RESET => rst,
              D0 => tmds_r(0), D1 => tmds_r(1), D2 => tmds_r(2), D3 => tmds_r(3),
              D4 => tmds_r(4), D5 => tmds_r(5), D6 => tmds_r(6), D7 => tmds_r(7),
              D8 => tmds_r(8), D9 => tmds_r(9));

  -- TMDS clock channel: constant "1111100000" pattern -> a clock at pixel rate
  ser_clk : OSER10
    port map (Q => ser_c, FCLK => serial_clk, PCLK => pixel_clk, RESET => rst,
              D0 => '1', D1 => '1', D2 => '1', D3 => '1', D4 => '1',
              D5 => '0', D6 => '0', D7 => '0', D8 => '0', D9 => '0');

  ----------------------------------------------------------------------------
  -- Pseudo-differential (ELVDS) output buffers
  ----------------------------------------------------------------------------
  obuf_clk  : ELVDS_OBUF port map (O => tmds_clk_p, OB => tmds_clk_n, I => ser_c);
  obuf_blue : ELVDS_OBUF port map (O => tmds_d0_p,  OB => tmds_d0_n,  I => ser_b);
  obuf_grn  : ELVDS_OBUF port map (O => tmds_d1_p,  OB => tmds_d1_n,  I => ser_g);
  obuf_red  : ELVDS_OBUF port map (O => tmds_d2_p,  OB => tmds_d2_n,  I => ser_r);

  ----------------------------------------------------------------------------
  -- LED0 lights up (active low) when the PLL is locked
  ----------------------------------------------------------------------------
  led <= "11111" & (not pll_lock);

end architecture rtl;
