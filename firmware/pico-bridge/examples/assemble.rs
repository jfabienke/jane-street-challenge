//! Assemble standalone lanes with the same parser as pio_asm!.
fn main() {
    for name in std::env::args().skip(1) {
        let source = std::fs::read_to_string(&name).unwrap();
        let programs =
            pio_parser::Parser::<32>::parse_file(&source).unwrap_or_else(|e| panic!("{name}: {e}"));
        assert_eq!(programs.len(), 1);
        for (lane, p) in programs {
            let code = p.program.code;
            assert!(
                code.len() + 8 <= 32
                    && p.program.wrap.source as usize + 1 == code.len()
                    && p.program.wrap.target == 0
            );
            println!("{lane} {code:?}");
        }
    }
}
