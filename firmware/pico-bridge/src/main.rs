#![no_std]
#![no_main]

#[cfg(any(
    all(feature = "msc", feature = "wing"),
    all(feature = "fixture", any(feature = "msc", feature = "wing"))
))]
compile_error!("Select one physical interface per board image");

use embassy_executor::Spawner;
use embassy_futures::join::join;
use embassy_rp::{
    bind_interrupts, dma,
    gpio::{Input, Level, Output, Pull},
    peripherals::{DMA_CH0, DMA_CH1, PIO0},
    pio::{Config, Direction, InterruptHandler, Pio, ShiftDirection, StateMachine},
};
use embassy_time::{Duration, Timer, with_timeout};
use host_bus::{HostStatus, ParallelHostBus};
use panic_halt as _;
use pico_bridge::{Error, Transport, Wire};

bind_interrupts!(struct Irqs {
    PIO0_IRQ_0 => InterruptHandler<PIO0>;
    DMA_IRQ_0 => dma::InterruptHandler<DMA_CH0>, dma::InterruptHandler<DMA_CH1>;
});

struct Pico {
    sm: StateMachine<'static, PIO0, 0>,
    send: dma::Channel<'static>,
    receive: dma::Channel<'static>,
    dreq: Input<'static>,
    irq: Input<'static>,
}

impl Wire for Pico {
    async fn exchange(&mut self, data: &[u8], samples: &mut [u8]) -> Result<(), Error> {
        if data.is_empty() || data.len() != samples.len() {
            return Err(Error::Length);
        }
        let (rx, tx) = self.sm.rx_tx();
        // RP2350 replicates narrow writes on the bus. Only the low byte of
        // each OSR/ISR matters. Always arm the receive channel first.
        let read = rx.dma_pull(&mut self.receive, samples, false);
        let write = tx.dma_push(&mut self.send, data, false);
        if with_timeout(Duration::from_secs(10), join(read, write))
            .await
            .is_err()
        {
            self.sm.set_enable(false);
            self.sm.clear_fifos();
            return Err(Error::Timeout);
        }
        Ok(())
    }

    fn pins(&self) -> HostStatus {
        HostStatus {
            busy: false,
            overrun: false,
            dreq: self.dreq.is_high(),
            irq: self.irq.is_high(),
        }
    }
}

#[embassy_executor::main]
async fn main(_spawner: Spawner) {
    let p = embassy_rp::init(Default::default());
    let mut led = Output::new(p.PIN_25, Level::Low);
    let mut pio = Pio::new(p.PIO0, Irqs);
    let common = &mut pio.common;
    // Explicit pushes keep six return bits together, including the status
    // tag. A blocking FIFO operation or DREQ wait always holds STROBE low.
    let prog = pio::pio_asm!(
        r#"
        .side_set 1
        .wrap_target
        pull block    side 0
        out x, 1      side 0
        jmp !x ready  side 0
        wait 1 gpio 16 side 0
    ready:
        out pins, 7   side 0
        nop           side 1 [2]
        in pins, 6    side 1
        push block    side 0
        .wrap
    "#
    );
    let program = common.load_program(&prog.program);
    let strobe = common.make_pio_pin(p.PIN_2);
    let out = [
        common.make_pio_pin(p.PIN_3),
        common.make_pio_pin(p.PIN_4),
        common.make_pio_pin(p.PIN_5),
        common.make_pio_pin(p.PIN_6),
        common.make_pio_pin(p.PIN_7),
        common.make_pio_pin(p.PIN_8),
        common.make_pio_pin(p.PIN_9),
    ];
    let inp = [
        common.make_pio_pin(p.PIN_10),
        common.make_pio_pin(p.PIN_11),
        common.make_pio_pin(p.PIN_12),
        common.make_pio_pin(p.PIN_13),
        common.make_pio_pin(p.PIN_14),
        common.make_pio_pin(p.PIN_15),
    ];
    let outputs = out.each_ref();
    let inputs = inp.each_ref();
    let mut cfg = Config::default();
    cfg.use_program(&program, &[&strobe]);
    cfg.set_out_pins(&outputs);
    cfg.set_in_pins(&inputs);
    cfg.shift_in.direction = ShiftDirection::Left;
    cfg.shift_out.direction = ShiftDirection::Right;
    cfg.clock_divider = 4u8.into(); // 150 / 4 MHz PIO, 4 high ticks, >=5 low
    let mut sm = pio.sm0;
    sm.set_config(&cfg);
    sm.set_pins(Level::Low, &[&strobe]);
    sm.set_pin_dirs(Direction::Out, &[&strobe]);
    sm.set_pin_dirs(Direction::Out, &outputs);
    sm.set_pin_dirs(Direction::In, &inputs);
    sm.set_enable(true);
    let io = Pico {
        sm,
        send: dma::Channel::new(p.DMA_CH0, Irqs),
        receive: dma::Channel::new(p.DMA_CH1, Irqs),
        dreq: Input::new(p.PIN_16, Pull::Down),
        irq: Input::new(p.PIN_17, Pull::Down),
    };
    let timing = host_bus::PioTimingConfig::new(4, 5, 4, 0, 1).unwrap();
    let mut bus = ParallelHostBus::with_timing(Transport(io), timing);
    Timer::after_millis(500).await;
    let result: Result<(), Error> = async {
        pico_bridge::probe(&mut bus).await?;
        #[cfg(feature = "msc")]
        {
            let addr = option_env!("PROTOSEQ_USB_ADDRESS")
                .unwrap_or("62")
                .parse()
                .map_err(|_| Error::Protocol)?;
            pico_bridge::usb::serve(&mut bus, addr).await?;
        }
        #[cfg(feature = "fixture")]
        pico_bridge::fixtures::run(
            &mut bus,
            option_env!("PROTOSEQ_FIXTURE").unwrap_or("spi_flash"),
        )
        .await?;
        #[cfg(not(any(feature = "wing", feature = "msc", feature = "fixture")))]
        pico_bridge::loopback(&mut bus, 1024).await?;
        #[cfg(feature = "wing")]
        {
            let count = option_env!("PROTOSEQ_ARP_REQUESTS")
                .unwrap_or("1")
                .parse()
                .map_err(|_| Error::Length)?;
            pico_bridge::ethernet::serve(&mut bus, count).await?;
        }
        Ok(())
    }
    .await;
    if result.is_ok() {
        led.set_high();
        core::future::pending::<()>().await;
    }
    loop {
        led.toggle();
        Timer::after_millis(125).await;
    }
}
