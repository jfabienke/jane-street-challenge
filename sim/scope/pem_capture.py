"""Emit a pemctl capture from the actual SPI flash bench and its host FIFO reads."""
import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from capture import ROOT, run_bench, section


def capture():
    monitor = """
      reg reported = 0;
      wire [12:0] bus_state = {bench.dut.tx_fifo_occ, bench.dut.rx_fifo_occ,
                               bench.dut.u_sbb07.csr_irq_status, bench.uo_out[7:6]};
      reg [12:0] previous_bus;
      always @(negedge bench.clk) begin
        #1;
        if (!reported && bus_state !== previous_bus) begin
          $display("BUS %0d %0d %0d %0d %0d %0d", cycle, bench.dut.tx_fifo_occ,
                   bench.dut.rx_fifo_occ, bench.dut.u_sbb07.csr_irq_status,
                   bench.uo_out[7], bench.uo_out[6]);
          previous_bus = bus_state;
        end
        if (!reported && bench.got_words === 4) begin
          reported = 1;
          $display("PEM %0d %0d %0d %0d %0d %0d %0d %02h %02h %02h %02h",
            cycle, bench.dut.u_sbb07.u_csr_bank.core_status_wire,
            bench.dut.u_sbb07.u_csr_bank.dma_status_wire, bench.dut.u_sbb07.csr_irq_status,
            bench.uo_out[6], bench.uo_out[7],
            {bench.dut.csr_timestamp_b3, bench.dut.csr_timestamp_b2,
             bench.dut.csr_timestamp_b1, bench.dut.csr_timestamp_b0},
            bench.rx_words[0][7:0], bench.rx_words[1][7:0],
            bench.rx_words[2][7:0], bench.rx_words[3][7:0]);
        end
      end
    """
    with TemporaryDirectory() as work:
        log = run_bench("tb_spi_flash", Path(work), extra_monitor=monitor)
    window = log.split("[Step 3]", 1)[1].split("[Step 4]", 1)[0]
    report, = [line.split()[1:] for line in window.splitlines() if line.startswith("PEM ")]
    tick, core, dma, irq, dreq, irq_line, stamp = map(int, report[:7])
    edges = section(log, "[Step 3]", "[Step 4]")
    bus_events = []
    for line in window.splitlines():
        if line.startswith("BUS "):
            t, tx, rx, flags, irq_pin, dreq_pin = map(int, line.split()[1:])
            bus_events.append(dict(tick=t, tx_words=tx, rx_words=rx, irq_flags=flags,
                                   irq=bool(irq_pin), dreq=bool(dreq_pin)))
    image = ROOT / "compiler/proto-asm/examples/spi_flash.hex"
    return {
        "format": "pem.capture.v1", "origin": "rtl", "operation": "spi-flash-id",
        "status": {
            "board": "tb_spi_flash", "firmware": None, "image": image.name,
            "image_sha256": hashlib.sha256(image.read_bytes()).hexdigest(),
            "clock_domain": "asic_core", "clock_hz": 50_000_000, "tick": tick,
            "core_status": core, "dma_status": dma, "irq_status": irq,
            "dreq": bool(dreq), "irq": bool(irq_line), "asic_timestamp": stamp,
            "dropped_records": 0,
        },
        "bus_events": bus_events,
        "edges": [[t, int(pins, 2)] for t, pins in edges],
        "rx_fifo": [int(byte, 16) for byte in report[7:]],
    }


if __name__ == "__main__":
    print(json.dumps(capture(), separators=(",", ":")))
