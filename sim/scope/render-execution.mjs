// Generate the README replay from instruction issue and engine-let probes.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const local = path => new URL(path, import.meta.url);
const example = local('../../compiler/proto-asm/examples/spi_flash.pasm');
const assembly = readFileSync(example, 'utf8').split('\n').map(line => line.split('//')[0].trim())
  .filter(line => line && !line.endsWith(':') && !line.startsWith('.'));
const image = readFileSync(new URL('spi_flash.hex', example), 'utf8').trim().toLowerCase().split(/\s+/);
const trace = JSON.parse(execFileSync('python3', [fileURLToPath(local('capture.py')), 'spi-execution'],
  { encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] }));
assert.equal(assembly.length, image.length);
for (const row of trace) {
  row.pc = Number(row.pc);
  row.cycle = Number(row.cycle);
  assert.equal(row.word, image[row.pc], 'issued word differs from program SRAM image');
}

// Follow the command byte from the successful FIFO poll through the next byte launch.
const select = trace.findIndex(row => row.pc === 2);
const launch = select + 1;
const next = trace.findIndex((row, i) => i > launch && row.pc === 3);
assert.ok(select >= 2 && next > launch);
const rows = trace.slice(select - 2, next + 1);
assert.ok(rows.every((row, i) => !i || row.cycle === rows[i - 1].cycle + 1));
assert.deepEqual(rows.slice(0, 6).map(row => row.pc), [0, 1, 2, 3, 4, 5]);
assert.deepEqual(rows.slice(-7).map(row => row.pc), [4, 5, 6, 7, 8, 9, 3]);
const issue = rows[3];
assert.equal(rows[0].predicate, '0');
assert.equal(rows[2].strobes, '0001');
assert.equal(issue.strobes, '1110'); // actual load, pop, start, pin_oe inputs
assert.equal(rows[2].queued, '1');
assert.equal(issue.queued, '0');
assert.equal(issue.shift, '9f000000');
assert.equal(issue.timer, '15');
assert.equal(rows.at(-7).predicate, '0');
assert.equal(rows.at(-5).predicate, '0');
assert.equal(rows.at(-1).strobes, '1110');
assert.equal(rows.at(-1).shift, '00000000');
const rises = rows.filter((row, i) => i && row.pins[1] === '1' && rows[i - 1].pins[1] === '0');
assert.equal(rises.map(r => r.pins[2]).join(''), '10011111');

const frames = [];
function show(row, seconds, caption) {
  assert.ok(row && (!frames.length || row.cycle > frames.at(-1).row.cycle));
  frames.push({ row, seconds, caption });
}
show(rows[0], 1.7, 'The host has queued the command. The empty-FIFO branch falls through.');
show(rows[1], 0.8, 'The sequencer issues the NOP after the FIFO test.');
show(rows[2], 1.6, 'Pin control requests chip select on channel 2. Watch CS# on the following edge.');
show(issue, 3.8, 'One word loads the shifter, pops the FIFO and starts timer 0 on the same edge.');
show(rows[4], 1.6, 'The serializer is busy. PC 04 branches back to itself after its delay slot.');
show(rows[5], 1.4, 'PC 05 issues a NOP. Timer 0 keeps counting while the sequencer loops.');
for (const [i, row] of rises.entries()) {
  show(row, i === 7 ? 1.8 : 0.8, i === 7
    ? 'The flash samples the eighth bit. The command on MOSI is 10011111, or 0x9F.'
    : `The flash samples bit ${7 - i} on rising SCK. The timer and shifter pace the wire.`);
  if (i === 0) {
    const zero = rows.find(r => r.cycle > row.cycle && r.timer === '0');
    show(zero, 1.1, 'Timer 0 reaches zero. Its periodic reload paces the next shift.');
    show(rows.find(r => r.cycle > zero.cycle && r.shift !== issue.shift), 1.1,
      'The shifter advances one bit while PC 04 is still testing the busy flag.');
  }
}
show(rows.at(-7), 1.5, 'Busy is now clear. The sequencer leaves the wait loop after PC 05.');
show(rows.at(-5), 1.5, 'Another word is queued. The empty-FIFO branch to end_burst falls through.');
show(rows.at(-3), 1.5, 'The unconditional branch targets PC 03 to start the next byte.');
show(rows.at(-2), 1.0, 'PC 09 is the branch delay slot. Chip select stays low.');
show(rows.at(-1), 2.8, 'The same three strobes launch a dummy byte so the flash can clock out its reply.');

const paper = '#e7eee9', muted = '#aabdc3', green = '#7be2bf', gold = '#ffbf78', blue = '#a3c6f9';
const panel = '#14232d', line = '#36505d';
const hex = pc => pc.toString(16).toUpperCase().padStart(2, '0');
function rect(x, y, width, height, fill, stroke = 'none', radius = 6) {
  return `<rect x="${x}" y="${y}" width="${width}" height="${height}" rx="${radius}" fill="${fill}" stroke="${stroke}"/>`;
}
function txt(x, y, value, cls = 'body', color = paper) {
  const safe = String(value).replaceAll('&', '&amp;').replaceAll('<', '&lt;');
  return `<text x="${x}" y="${y}" class="${cls}" fill="${color}">${safe}</text>`;
}
const duration = frames.reduce((sum, f) => sum + f.seconds, 0);
let elapsed = 0;
for (const frame of frames) {
  frame.percent = +(100 * elapsed / duration).toFixed(4);
  elapsed += frame.seconds;
}
const staticIndex = frames.findIndex(f => f.row === issue);
const styles = [];
// Emit one element per distinct drawing and only change it on the sampled edges.
function replay(draw) {
  const drawings = frames.map(({ row, caption }) => draw(row, caption));
  return [...new Set(drawings)].filter(Boolean).map(drawing => {
    const id = 'state' + styles.length;
    let previous;
    const changes = [];
    for (const [i, value] of drawings.entries()) {
      const on = Number(value === drawing);
      if (on !== previous) changes.push(`${frames[i].percent}%{opacity:${on}}`);
      previous = on;
    }
    // Explicit last key avoids interpolating back to the static poster at loop end.
    changes.push(`100%{opacity:${previous}}`);
    styles.push(`@keyframes ${id}{${changes.join('')}} .${id}{animation-name:${id}}`);
    return `<g class="state ${id}" opacity="${Number(drawings[staticIndex] === drawing)}">${drawing}</g>`;
  }).join('\n');
}

// Program listing. Keep long instructions intact, wrapping one VLIW across two lines.
const addresses = [];
let baseline = 149;
const listing = assembly.map((insn, pc) => {
  const y = baseline;
  addresses.push(y);
  const bundle = pc === issue.pc;
  baseline += bundle ? 39 : 24;
  const source = bundle ? insn.split(', timer0') : [insn];
  return txt(47, y, hex(pc), 'mono', muted) + txt(82, y, bundle ? source[0] + ',' : source[0], 'code') +
    (bundle ? txt(82, y + 16, 'timer0' + source[1], 'code') : '');
}).join('\n');
const pointer = replay(r => rect(34, addresses[r.pc] - 15, 365, r.pc === 3 ? 39 : 23, '#28413e', '#578775', 4) +
  `<path d="M35 ${addresses[r.pc] - 13}v18" stroke="${green}" stroke-width="3"/>`);
const word = replay(r => txt(449, 159, r.word.toUpperCase().match(/.{4}/g).join(' '), 'word'));
const clock = replay(r => txt(847, 105, `CLK +${r.cycle - rows[0].cycle} · PC ${hex(r.pc)}`, 'mono', green));

// Fan-out and strobes show the instruction inputs. The data readouts are post-edge.
const engines = [
  { x: 431, title: 'TX SHIFTER', unit: 'SBB-01', field: 'b46  SHIFT_LOAD', color: green,
    value: r => '0x' + r.shift.toUpperCase(), detail: 'shift register' },
  { x: 628, title: 'TX FIFO', unit: 'SBB-06', field: 'b12  TX_POP', color: gold,
    value: r => r.queued + ' / 4 words', detail: 'FIFO occupancy' },
  { x: 825, title: 'TIMER 0', unit: 'SBB-05', field: 'b17  START', color: blue,
    value: r => r.timer.padStart(2, '0'), detail: 'down-counter' },
];
const cards = engines.map(({ x, title, unit, field, color, value, detail }, i) => {
  const cx = x + 92;
  const route = `M720 186v15H${cx}v25`;
  return `<path d="${route}" class="wire"/>` +
    rect(x, 227, 184, 122, panel, line) +
    replay(r => r.strobes[i] === '1'
      ? `<path d="${route}" fill="none" stroke="${color}" stroke-width="2.5"/>` +
        rect(x, 227, 184, 122, '#20333a', color) + `<circle cx="${cx}" cy="224" r="3" fill="${color}"/>` : '') +
    txt(x + 12, 249, unit + '  ' + title, 'unit', color) +
    txt(x + 12, 274, field, 'mono') + replay(r => txt(x + 12, 309, value(r), 'value')) +
    txt(x + 12, 332, detail, 'small', muted);
}).join('\n');

const bits = replay(r => {
  const sampled = rises.filter(edge => edge.cycle <= r.cycle);
  return Array.from({ length: 8 }, (_, i) => {
    const x = 691 + i * 38;
    return rect(x, 392, 32, 34, sampled[i] ? '#28453e' : '#192c36', sampled[i] ? '#557f70' : line, 3) +
      txt(x + 10, 415, sampled[i]?.pins[2] ?? '·', 'digit', sampled[i] ? green : muted);
  }).join('');
});
const pins = replay(r => txt(449, 408, 'CS# ' + r.pins[0] + '   SCK ' + r.pins[1], 'value') +
  txt(449, 437, 'MOSI ' + r.pins[2], 'mono', green));
const caption = replay((r, note) => txt(37, 531, note, 'caption'));
const body = [
  rect(1, 1, 1038, 552, '#0f1c25', line, 14),
  txt(29, 44, 'Inside the VLIW sequencer', 'title'),
  txt(30, 72, 'An SPI flash read, from the executing SRAM address to the bits on MOSI.', 'body', muted),
  rect(23, 88, 386, 404, panel, line),
  txt(37, 117, 'CONTROL SRAM', 'heading', green), txt(189, 117, 'spi_flash.pasm', 'mono', muted),
  pointer, listing, txt(449, 105, 'SELECTED RTL CLOCK EDGES', 'unit', muted), clock,
  rect(431, 118, 578, 68, panel, line),
  txt(450, 139, 'SBB-03   ISSUED VLIW', 'unit', green), word, cards,
  rect(431, 361, 578, 131, panel, line),
  txt(449, 383, 'SBB-04   SPI PINS', 'unit', blue),
  txt(691, 383, 'FLASH SAMPLES MOSI ON RISING SCK', 'unit', green), bits, pins,
  txt(691, 449, 'bit 7', 'small', muted), txt(959, 449, 'bit 0', 'small', muted),
  txt(449, 476, 'Pad 6 selects the flash. Pad 4 clocks data from pad 0.', 'small', muted),
  rect(23, 502, 986, 38, '#1c3037'), caption,
].join('\n');
const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="1040" height="554" viewBox="0 0 1040 554" role="img" aria-labelledby="title desc">
<title id="title">Executing spi_flash.pasm on the protocol emulator ASIC</title>
<desc id="desc">The trace follows selected core clocks. The executing instruction is highlighted at left. PC 03 loads the TX shifter with 9F000000, pops the FIFO and starts timer 0 in one clock. The sequencer tests tx_frame_busy at PC 04 while the engine-lets clock out 9F. PC 08 branches back for the next byte through delay slot 09.</desc>
<style>
text{font-family:system-ui,sans-serif}.title{font-size:32px;font-weight:680}.body,.caption{font-size:17px}.small{font-size:13px}
.mono,.unit,.word,.value,.digit,.code,.heading{font-family:ui-monospace,Menlo,Consolas,monospace}
.mono{font-size:14px}.unit,.code{font-size:13px}.unit,.heading{font-weight:bold}.heading{font-size:15px;letter-spacing:1px}
.word,.value{font-size:21px}.word{letter-spacing:2px}.digit{font-size:19px}.wire{stroke:#47616c;stroke-width:1.5;fill:none}
@media(prefers-reduced-motion:no-preference){.state{animation-duration:${duration.toFixed(2)}s;animation-timing-function:steps(1,end);animation-iteration-count:infinite}${styles.join('\n')}}
</style>
${body}
</svg>
`;
writeFileSync(local('../../docs/architecture/vliw-execution.svg'), svg);
