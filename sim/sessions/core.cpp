// Pin adapter. One rising edge per call, with synchronous 256 x 64 SRAM.
#include "Vproto_core.h"
#include "verilated.h"
#include <array>
#include <cstdint>
#include <memory>

struct Core {
    std::unique_ptr<VerilatedContext> ctx;
    Vproto_core dut;
    std::array<uint64_t, 256> ram{};
    Core() : ctx(std::make_unique<VerilatedContext>()), dut(ctx.get()) {}
};

extern "C" Core *create_core() { return new Core; }
extern "C" void destroy_core(Core *c) { c->dut.final(); delete c; }
extern "C" unsigned tick(Core *c, unsigned reset_n, unsigned bus, unsigned pins) {
    auto &d = c->dut;
    d.rst_n = reset_n;
    d.ui_in = bus;
    d.uio_in = pins;
    d.clk = 0;
    d.eval();
    const auto data = c->ram[d.mem_addr];
    if (d.mem_en && d.mem_we) c->ram[d.mem_addr] = d.mem_wdata;
    d.clk = 1;
    d.eval();
    d.mem_rdata = data;
    d.eval();
    return d.uo_out | (unsigned(d.uio_out) << 8) | (unsigned(d.uio_oe) << 16)
           | (unsigned(d.trapped) << 24);
}
