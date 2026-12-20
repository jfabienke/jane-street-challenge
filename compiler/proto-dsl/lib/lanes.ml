(* Standalone lanes own the pins. They are separate from the shared parallel
   bus. A lane is valid only for a known wire contract, never a similar CSR. *)
type t = { cycles : int; pins : string; io : string; body : string }

let lane ?(cycles = 8) ?(pins = "1 opt") io body = { cycles; pins; io; body }

let uart = lane "8N1 TX. OUT and SIDE on TX. Shift right, one byte per pull."
  {|pull block side 1 [7]
set x, 7 side 0 [7]
bits:
out pins, 1 [6]
jmp x-- bits|}

let serial_frame dmx =
  let break_bits, mark, stop =
    if dmx then (24, "nop side 1 [7]\nnop side 1 [7]\n", "nop side 1 [7]\n")
    else (13, "", "")
  in
  lane "OUT and SIDE on TX. Shift right. Pull byte count minus one, then framed bytes including start code or LIN sync, PID, data and checksum."
    (Printf.sprintf {|pull block side 1
out y, 16 side 1
set x, %d side 0 [7]
hold:
jmp x-- hold side 0 [7]
%snop side 1 [6]
next_byte:
pull block side 1
set x, 7 side 0 [7]
bits:
out pins, 1 [6]
jmp x-- bits
%sjmp y-- next_byte side 1 [6]|} (break_bits - 2) mark stop)

let eeprom = lane ~pins:"1 opt pindirs"
  "SET, OUT and IN on SDA. SIDE on SCL. Latches low, external pulls. Shift inverted MSB-first bytes left. Seven pulls, seven ACK bits in ISR, no clock stretching."
  {|pull block side 0
set pindirs, 1 side 0 [3]
set y, 6 side 1
byte_start:
set x, 7 side 1
bits:
out pindirs, 1 side 1 [3]
nop side 0 [2]
jmp x-- bits side 0
set pindirs, 0 side 1 [3]
nop side 0 [1]
in pins, 1 side 0 [1]
jmp y-- more side 1
set pindirs, 1 side 1 [3]
nop side 0 [3]
set pindirs, 0 side 0 [3]
push block side 0
jmp done
more:
pull block side 1
jmp byte_start
done:
nop side 0|}

let jtag = lane
  "IDCODE scan. SET and OUT on TMS, SIDE on TCK, IN on TDO, hold TDI low. Shift right both ways. Pull 0x5f then 0x80000000. Push IDCODE."
  {|pull block side 0
set x, 8 side 0
enter:
out pins, 1 side 0 [3]
jmp x-- enter side 1 [3]
pull block side 0
set x, 31 side 0
scan:
out pins, 1 side 0 [3]
in pins, 1 side 1 [2]
jmp x-- scan side 1
set pins, 1 side 0 [3]
nop side 1 [3]
set pins, 0 side 0 [3]
nop side 1 [3]
push block side 0|}

let sent = lane
  "SENT fast TX. SIDE on output. Shift right. Pull total ticks minus seven per pulse (49 for sync, 5+n for each nibble including CRC). Keep FIFO supplied."
  {|pull block side 1 [7]
out y, 6 side 0 [7]
set x, 2 side 0 [7]
low:
jmp x-- low side 0 [7]
high:
jmp y-- high side 1 [7]|}

(* pull at wrap supplies the last high tick of the preceding SENT pulse.
   y counts high ticks minus two. *)
let pwm dshot =
  let lead, extra = if dshot then (2, 3) else (3, 2) in
  lane (if dshot then "DShot600 TX. SIDE on output. Shift left, autopull 16 MSB-aligned bits. Host supplies frame gap."
        else "WS2812B TX. SIDE on output. Shift left, autopull 24 MSB-aligned GRB bits. Host supplies reset gap.")
    (Printf.sprintf {|next_bit:
out x, 1 side 0 [%d]
jmp !x zero side 1 [2]
jmp next_bit side 1 [%d]
zero:
nop side 0 [%d]|} (lead - 1) (extra - 1) (extra - 1))

let sir = lane ~cycles:16
  "Active-high SIR. SIDE on LED. Shift right, autopull 10 bits including start and stop."
  {|out x, 1 side 0
jmp !x pulse side 0
nop side 0 [2]
jmp rest side 0 [2]
pulse:
nop side 1 [2]
nop side 0 [2]
rest:
nop side 0 [7]|}

let find (spec : Ast.protocol_spec) =
  if not (List.exists (fun (s : Ast.protocol_spec) ->
      s.name = spec.name && s.wire = spec.wire && s.timing = spec.timing)
      Specs.all_specs) then None
  else match spec.name with
  | "uart_tx" | "midi" -> Some uart
  | "i2c_eeprom" | "i2c_eeprom_looped" -> Some eeprom
  | "spi_flash" -> Some (lane "Mode 0. OUT MOSI, IN MISO, SIDE SCK. Shift left, autopull and autopush 8. Host drives CS."
      "out pins, 1 side 0 [3]\nin pins, 1 side 1 [3]")
  | "apa102" -> Some (lane "APA102 TX. OUT data, SIDE clock. Shift left, autopull 32 including start and end words."
      "out pins, 1 side 0 [3]\nnop side 1 [3]")
  | "dmx512" -> Some (serial_frame true)
  | "lin_2_2" | "lin" -> Some (serial_frame false)
  | "sent_frame" -> Some sent
  | "jtag" -> Some jtag
  | "irda_sir" -> Some sir
  | "ws2812b" -> Some (pwm false)
  | "dshot600" -> Some (pwm true)
  | _ -> None
