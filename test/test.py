# SPDX-FileCopyrightText: © 2026 Pablo Martín Villanueva
# SPDX-License-Identifier: Apache-2.0

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles


async def reset_dut(dut):
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 1)


@cocotb.test()
async def test_reset_prediction_zero(dut):
    """After reset all TA = 8 (at threshold), so every clause includes
    contradictory literal pairs (x_i AND ~x_i) → clause_out = 0 for all
    inputs → prediction = 0."""
    clock = Clock(dut.clk, 10, unit="us")
    cocotb.start_soon(clock.start())
    await reset_dut(dut)

    for features in [0b0000, 0b0001, 0b0101, 0b1010, 0b1111]:
        dut.ui_in.value = features  # train_mode=0
        await ClockCycles(dut.clk, 1)
        assert dut.uo_out.value == 0, (
            f"Expected 0 after reset with features={features:#06b}, "
            f"got {int(dut.uo_out.value)}"
        )


@cocotb.test()
async def test_unused_outputs_always_zero(dut):
    """uo_out[7:1], uio_out, and uio_oe must always be tied to 0."""
    clock = Clock(dut.clk, 10, unit="us")
    cocotb.start_soon(clock.start())
    await reset_dut(dut)

    for features in [0b0000, 0b1111]:
        dut.ui_in.value = features
        await ClockCycles(dut.clk, 1)
        assert (int(dut.uo_out.value) & 0xFE) == 0, "uo_out[7:1] must be 0"
        assert int(dut.uio_out.value) == 0, "uio_out must be 0"
        assert int(dut.uio_oe.value) == 0, "uio_oe must be 0"


@cocotb.test()
async def test_train_target1_predicts_1(dut):
    """One training step with target=1:
    - Clauses 0,1 (positive polarity, matches target) get Type I feedback.
      Clause is inactive → all TA decrement: 8 → 7 → no inclusions → vacuously true (output=1).
    - Clauses 2,3 (negative polarity, opposes target) get Type II feedback.
      Clause is inactive → no action → TA stay at 8 → contradictions → output=0.
    Result: pos_votes=2 > neg_votes=0 → prediction=1 for any features."""
    clock = Clock(dut.clk, 10, unit="us")
    cocotb.start_soon(clock.start())
    await reset_dut(dut)

    # train_mode=1 (bit5=1), target=1 (bit4=1), features=0b0001
    dut.ui_in.value = (1 << 5) | (1 << 4) | 0b0001
    await ClockCycles(dut.clk, 1)  # one training clock edge

    # Switch to inference and verify prediction for various feature inputs
    for features in [0b0000, 0b0001, 0b0101, 0b1111]:
        dut.ui_in.value = features  # train_mode=0
        await ClockCycles(dut.clk, 1)
        assert dut.uo_out.value == 1, (
            f"Expected prediction=1 after training target=1, "
            f"features={features:#06b}, got {int(dut.uo_out.value)}"
        )


@cocotb.test()
async def test_train_target0_predicts_0(dut):
    """One training step with target=0:
    - Clauses 2,3 (negative polarity, matches target) get Type I feedback.
      Clause is inactive → all TA decrement: 8 → 7 → no inclusions → vacuously true (output=1).
    - Clauses 0,1 (positive polarity, opposes target) get Type II feedback.
      Clause is inactive → no action → TA stay at 8 → contradictions → output=0.
    Result: pos_votes=0 < neg_votes=2 → prediction=0 for any features."""
    clock = Clock(dut.clk, 10, unit="us")
    cocotb.start_soon(clock.start())
    await reset_dut(dut)

    # train_mode=1 (bit5=1), target=0 (bit4=0), features=0b0001
    dut.ui_in.value = (1 << 5) | 0b0001
    await ClockCycles(dut.clk, 1)  # one training clock edge

    # Switch to inference and verify prediction for various feature inputs
    for features in [0b0000, 0b0001, 0b0101, 0b1111]:
        dut.ui_in.value = features  # train_mode=0
        await ClockCycles(dut.clk, 1)
        assert dut.uo_out.value == 0, (
            f"Expected prediction=0 after training target=0, "
            f"features={features:#06b}, got {int(dut.uo_out.value)}"
        )
