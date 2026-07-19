// w5500_regs.vh - W5500 register and opcode definitions.
localparam [15:0]
    W5500_GAR       = 16'h0001,
    W5500_SUBR      = 16'h0005,
    W5500_SHAR      = 16'h0009,
    W5500_SIPR      = 16'h000F,
    W5500_VERSIONR  = 16'h0039;

localparam [7:0] W5500_VERSION_VAL = 8'h04;

localparam [15:0]
    W5500_Sn_MR          = 16'h0000,
    W5500_Sn_CR          = 16'h0001,
    W5500_Sn_SR          = 16'h0003,
    W5500_Sn_PORT        = 16'h0004,
    W5500_Sn_DIPR        = 16'h000C,
    W5500_Sn_DPORT       = 16'h0010,
    W5500_Sn_TXBUF_SIZE  = 16'h001F,
    W5500_Sn_TX_FSR      = 16'h0020,
    W5500_Sn_TX_WR       = 16'h0024,
    W5500_Sn_KPALVTR     = 16'h002F;

localparam [7:0]
    W5500_CTRL_COMMON_RD = 8'h00,
    W5500_CTRL_COMMON_WR = 8'h04,
    W5500_CTRL_S0_REG_RD = 8'h08,
    W5500_CTRL_S0_REG_WR = 8'h0C,
    W5500_CTRL_S0_TX_RD  = 8'h10,
    W5500_CTRL_S0_TX_WR  = 8'h14;

localparam [7:0]
    W5500_MR_TCP = 8'h01,
    W5500_MR_UDP = 8'h02;

localparam [7:0]
    W5500_CMD_OPEN    = 8'h01,
    W5500_CMD_CONNECT = 8'h04,
    W5500_CMD_DISCON  = 8'h08,
    W5500_CMD_CLOSE   = 8'h10,
    W5500_CMD_SEND    = 8'h20;

localparam [7:0]
    W5500_SOCK_CLOSED      = 8'h00,
    W5500_SOCK_INIT        = 8'h13,
    W5500_SOCK_ESTABLISHED = 8'h17;
