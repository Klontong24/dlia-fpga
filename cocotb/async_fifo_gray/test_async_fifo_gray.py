"""
cocotb testbench for async_fifo_gray.v

DUT: Cliff Cummings-style async FIFO with gray-coded pointers.
     - 2 clock domains: wrclk (writer) and rdclk (reader)
     - Async reset (active high): aclr
     - 2-FF synchronizers for CDC (wp_gray -> read, rp_gray -> write)
     - q registered, rdvalid pulses 1 rdclk after do_read
     - overflow_sticky_wr latches HIGH if wrreq attempted while wrfull

Tests:
  1. test_basic_write_read   - write N items, read back N, verify order
  2. test_empty_full_flags   - flag transitions through CDC sync
  3. test_overflow_sticky    - sticky latches and stays
  4. test_rd_fill            - reader's view of fill level
  5. test_interleaved_rw     - parallel writer + reader, FIFO order intact
"""
import cocotb
from cocotb.triggers import RisingEdge, Timer
from cocotb.clock import Clock


# ---- Must match RTL parameters ---------------------------------------------
WIDTH = 14
DEPTH = 16
PTR_W = 4

WR_PERIOD_NS = 10                # writer @ 100 MHz
RD_PERIOD_NS = 13                # reader @ ~77 MHz (intentionally async)


# ---- Helpers ---------------------------------------------------------------

async def after_edge(clk):
    """Wait for rising edge AND let NBAs settle (cocotb 2.0 quirk)."""
    await RisingEdge(clk)
    await Timer(1, unit="ps")


async def reset(dut, hold_cycles=5):
    dut.aclr.value  = 1
    dut.wrreq.value = 0
    dut.rdreq.value = 0
    dut.wdata.value = 0
    for _ in range(hold_cycles):
        await RisingEdge(dut.wrclk)
    dut.aclr.value = 0
    # Let both clocks tick a few times so sync FFs settle
    for _ in range(hold_cycles):
        await RisingEdge(dut.rdclk)
        await RisingEdge(dut.wrclk)
    await Timer(1, unit="ps")


def start_clocks(dut):
    cocotb.start_soon(Clock(dut.wrclk, WR_PERIOD_NS, unit="ns").start())
    cocotb.start_soon(Clock(dut.rdclk, RD_PERIOD_NS, unit="ns").start())


async def write_one(dut, value):
    """Drive one write."""
    dut.wdata.value = int(value) & ((1 << WIDTH) - 1)
    dut.wrreq.value = 1
    await after_edge(dut.wrclk)
    dut.wrreq.value = 0


# ---- Test 1: basic write then read -----------------------------------------

@cocotb.test()
async def test_basic_write_read(dut):
    """Write DEPTH items, sync wait, read DEPTH items. Verify FIFO order."""
    start_clocks(dut)
    await reset(dut)

    N = DEPTH
    written = [(0x1234 + i * 37) & ((1 << WIDTH) - 1) for i in range(N)]

    # WRITE PHASE -- back-to-back writes at wrclk
    for k in range(N):
        dut.wdata.value = written[k]
        dut.wrreq.value = 1
        await after_edge(dut.wrclk)
    dut.wrreq.value = 0

    # Wait several rdclk cycles for wp_gray to sync into reader domain
    for _ in range(5):
        await RisingEdge(dut.rdclk)
    await Timer(1, unit="ps")

    # READ PHASE -- keep rdreq HIGH, sample q whenever rdvalid pulses
    received = []
    dut.rdreq.value = 1
    for _ in range(N + 20):                      # safety margin
        await after_edge(dut.rdclk)
        if dut.rdvalid.value == 1:
            received.append(int(dut.q.value))
            if len(received) == N:
                break
    dut.rdreq.value = 0

    dut._log.info(f"Wrote {N} items, read back {len(received)}")
    if received != written:
        dut._log.error(f"  written: {written}")
        dut._log.error(f"  read:    {received}")
    assert received == written, "FIFO ordering broken"


# ---- Test 2: empty/full flags ---------------------------------------------

@cocotb.test()
async def test_empty_full_flags(dut):
    """rdempty and wrfull must transition correctly through CDC."""
    start_clocks(dut)
    await reset(dut)

    # --- After reset: empty, not full ---
    assert dut.rdempty.value == 1, "FIFO should start empty"
    assert dut.wrfull.value  == 0, "FIFO should start non-full"

    # --- Write 1 item ---
    await write_one(dut, 0xABC)
    # CDC sync: writer sees wp update next wrclk; reader needs 2 rdclk to sync
    for _ in range(5):
        await RisingEdge(dut.rdclk)
    await Timer(1, unit="ps")

    assert dut.rdempty.value == 0, "rdempty should drop after first write syncs"
    assert dut.wrfull.value  == 0, "wrfull stays 0 with only 1 item"
    dut._log.info("After 1 write: rdempty=0, wrfull=0  OK")

    # --- Fill the FIFO (15 more writes -> total 16 = DEPTH) ---
    for k in range(DEPTH - 1):
        dut.wdata.value = 0x100 + k
        dut.wrreq.value = 1
        await after_edge(dut.wrclk)
    dut.wrreq.value = 0
    await after_edge(dut.wrclk)              # let wrfull register update

    assert dut.wrfull.value == 1, f"wrfull should be 1 after {DEPTH} writes"
    dut._log.info(f"After {DEPTH} writes: wrfull=1  OK")

    # --- Read 1 item -> wrfull should clear (after CDC) ---
    dut.rdreq.value = 1
    await after_edge(dut.rdclk)
    dut.rdreq.value = 0
    # Wait for rp_gray to sync into writer domain
    for _ in range(5):
        await RisingEdge(dut.wrclk)
    await Timer(1, unit="ps")

    assert dut.wrfull.value == 0, "wrfull should drop after 1 read syncs back"
    dut._log.info("After 1 read: wrfull clears  OK")


# ---- Test 3: overflow sticky ----------------------------------------------

@cocotb.test()
async def test_overflow_sticky(dut):
    """Writing while wrfull=1 latches overflow_sticky_wr HIGH forever."""
    start_clocks(dut)
    await reset(dut)

    assert dut.overflow_sticky_wr.value == 0, "sticky must start LOW"

    # Fill FIFO completely
    for k in range(DEPTH):
        dut.wdata.value = k
        dut.wrreq.value = 1
        await after_edge(dut.wrclk)
    # wrfull should now be 1
    assert dut.wrfull.value == 1, "wrfull should be 1 after filling"

    # Attempt one more write (wrreq=1 while wrfull=1) -> overflow attempt
    # Mask to WIDTH bits to satisfy cocotb 2.0 strict bit-width check
    dut.wdata.value = 0xDEAD & ((1 << WIDTH) - 1)
    dut.wrreq.value = 1
    await after_edge(dut.wrclk)

    assert dut.overflow_sticky_wr.value == 1, "sticky should latch after overflow"
    dut._log.info("overflow_sticky_wr latched  OK")

    # Drop wrreq, sticky must remain HIGH
    dut.wrreq.value = 0
    for _ in range(10):
        await after_edge(dut.wrclk)
    assert dut.overflow_sticky_wr.value == 1, "sticky must STAY HIGH"
    dut._log.info("sticky remains HIGH after wrreq drops  OK")


# ---- Test 4: rd_fill -------------------------------------------------------

@cocotb.test()
async def test_rd_fill(dut):
    """rd_fill = (gray-decoded synced wp) - rp_bin."""
    start_clocks(dut)
    await reset(dut)

    assert int(dut.rd_fill.value) == 0, "rd_fill should be 0 when empty"

    # Write 5 items, wait for sync
    N_WRITE = 5
    for k in range(N_WRITE):
        dut.wdata.value = 0xA0 + k
        dut.wrreq.value = 1
        await after_edge(dut.wrclk)
    dut.wrreq.value = 0
    for _ in range(5):
        await RisingEdge(dut.rdclk)
    await Timer(1, unit="ps")

    assert int(dut.rd_fill.value) == N_WRITE, \
        f"rd_fill = {int(dut.rd_fill.value)}, expected {N_WRITE}"
    dut._log.info(f"After {N_WRITE} writes + sync: rd_fill = {N_WRITE}  OK")

    # Read 2 items
    N_READ = 2
    received = 0
    dut.rdreq.value = 1
    while received < N_READ:
        await after_edge(dut.rdclk)
        if dut.rdvalid.value == 1:
            received += 1
    dut.rdreq.value = 0

    # rd_fill is updated immediately by rp_bin (same clock domain)
    await after_edge(dut.rdclk)
    expected = N_WRITE - N_READ
    assert int(dut.rd_fill.value) == expected, \
        f"rd_fill = {int(dut.rd_fill.value)}, expected {expected}"
    dut._log.info(f"After {N_READ} reads: rd_fill = {expected}  OK")


# ---- Test 5: interleaved writer + reader -----------------------------------

@cocotb.test()
async def test_interleaved_rw(dut):
    """Writer and reader run in parallel coroutines. FIFO order must hold."""
    start_clocks(dut)
    await reset(dut)

    N_TOTAL  = 40
    written  = []
    received = []

    async def writer():
        for k in range(N_TOTAL):
            val = (0xAA00 + k) & ((1 << WIDTH) - 1)
            # Wait until not full
            while dut.wrfull.value == 1:
                await after_edge(dut.wrclk)
            dut.wdata.value = val
            dut.wrreq.value = 1
            await after_edge(dut.wrclk)
            written.append(val)
        dut.wrreq.value = 0

    async def reader():
        dut.rdreq.value = 1
        # Generous loop bound; we exit early when N_TOTAL captured
        for _ in range(N_TOTAL * 8 + 200):
            await after_edge(dut.rdclk)
            if dut.rdvalid.value == 1:
                received.append(int(dut.q.value))
                if len(received) == N_TOTAL:
                    break
        dut.rdreq.value = 0

    w_task = cocotb.start_soon(writer())
    r_task = cocotb.start_soon(reader())
    await w_task
    await r_task

    dut._log.info(f"Interleaved: wrote {len(written)}, read {len(received)}")
    assert len(received) == N_TOTAL, f"Captured {len(received)}/{N_TOTAL}"
    if received != written:
        # Find first mismatch
        for i, (w, r) in enumerate(zip(written, received)):
            if w != r:
                dut._log.error(f"first diff at {i}: wrote=0x{w:04x}, read=0x{r:04x}")
                break
    assert received == written, "FIFO order broken under interleaved R/W"
