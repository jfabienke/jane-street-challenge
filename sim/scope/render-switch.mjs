// Rebuild with: node sim/scope/render-switch.mjs
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const local = path => new URL(path, import.meta.url);
const trace = JSON.parse(execFileSync('python3', [fileURLToPath(local('capture.py')), 'protocol-switch'],
  { encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] }));
const spiWords = readFileSync(local('../../compiler/proto-asm/examples/spi_flash.hex'), 'utf8').trim().split(/\s+/);
const { uart, spi, uartWords, writes } = trace;

// Match every observed SRAM write, including its address, against the two images.
assert.equal(uartWords.length, 7);
assert.equal(spiWords.length, 13);
const expectedWrites = [uartWords, spiWords].flatMap(words =>
  words.map((word, address) => [String(address), word.toLowerCase()]));
assert.deepEqual(writes.map(([, address, word]) => [address, word]), expectedWrites);
assert.equal(uartWords[2].toLowerCase(), '0000400000025000');
assert.equal(spiWords[3].toLowerCase(), uartWords[2].toLowerCase());

const level = (events, cycle, pin) => events.findLast(([t]) => t <= cycle)[1][pin];
const uartStart = uart.find(([, pins]) => pins[2] === '0')[0];
const uartFrame = Array.from({ length: 10 }, (_, i) => level(uart, uartStart + 8 + 16 * i, 2)).join('');
assert.equal(uartFrame, '0100000101'); // Start, 0x41 LSB first, stop.
const spiStart = spi.find(([, pins]) => pins[0] === '0')[0];
const spiEnd = spi.find(([t, pins]) => t > spiStart && pins[0] === '1')[0];
const rises = spi.filter(([t, pins], i) =>
  i > 0 && t >= spiStart && t < spiEnd && pins[1] === '1' && spi[i - 1][1][1] === '0');
assert.equal(rises.length, 32);
function decodeSpi(pin) {
  return rises.map(([, pins]) => pins[pin]).join('').match(/.{8}/g)
    .map(bits => parseInt(bits, 2).toString(16).toUpperCase().padStart(2, '0'));
}
assert.deepEqual(decodeSpi(2), ['9F', '00', '00', '00']);
const reply = decodeSpi(3);
assert.deepEqual(reply, ['00', '85', '60', '17']);
const reload = writes.slice(uartWords.length).map(([t]) => Number(t));
assert.ok(uartStart + 160 < reload[0] && reload.at(-1) < spiStart);

const amber = '#ffbf75', mint = '#79e4c4', blue = '#9ebfff';
const text = (x, y, content, cls = 'body', color = '', anchor = 'start') =>
  `<text x="${x}" y="${y}" class="${cls}" text-anchor="${anchor}"${color ? ` fill="${color}"` : ''}>${content}</text>`;
const box = (x, y, w, h, fill, stroke = 'none', r = 9) =>
  `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}" fill="${fill}" stroke="${stroke}"/>`;
const scale = (t, a, b, x, width) => +(x + width * (t - a) / (b - a)).toFixed(2);
const motion = [];
// Every timed overlay has a complete, legible static layer underneath.
function animate(name, keyframes) {
  motion.push(`@keyframes ${name}{${keyframes}} .${name}{animation:${name} 18s linear infinite}`);
}
function focus(name, from, to) {
  animate(name, `0%,100%{opacity:0}${from}%{opacity:0}${from + 1}%,${to - 1}%{opacity:1}${to}%{opacity:0}`);
}
focus('sending', 1, 26);
focus('loading', 27, 51);
focus('reading', 52, 99);

function cursor(name, x, y, width, height, from, to, color) {
  animate(name, `0%,${from}%{opacity:0;transform:translateX(0)}${from + 0.01}%{opacity:1;transform:translateX(0)}${to}%{opacity:1;transform:translateX(${width}px)}${to + 0.01}%,100%{opacity:0;transform:translateX(${width}px)}`);
  return `<g opacity="0" class="${name}"><path d="M${x} ${y}v${height}" stroke="${color}" stroke-width="1.6"/><circle cx="${x}" cy="${y}" r="3" fill="${color}"/></g>`;
}
function wave(events, pin, begin, end, x, width, top, color) {
  const y = bit => top + (bit === '1' ? 0 : 12);
  let previous = level(events, begin, pin);
  let d = `M${x} ${y(previous)}`;
  for (const [time, pins] of events) {
    if (time <= begin || time > end || pins[pin] === previous) continue;
    previous = pins[pin];
    d += `H${scale(time, begin, end, x, width)}V${y(previous)}`;
  }
  return `<path class="trace" stroke="${color}" d="${d}H${x + width}"/>`;
}

const uBegin = uartStart - 8, uEnd = uartStart + 168;
const sBegin = spiStart - 8, sEnd = spiEnd + 8;
const uartPlot = wave(uart, 2, uBegin, uEnd, 52, 260, 413, amber);
const stamp = cycle => scale(cycle, sBegin, sEnd, 480, 470);
const spiPlot = ['MOSI · 0', 'SCK · 4', 'MISO · 5', 'CS# · 6'].map((label, i) => {
  const y = 370 + i * 32;
  const color = [mint, blue, amber, '#b1c4cc'][i];
  return text(380, y + 11, label, 'mono', color) +
    wave(spi, [2, 1, 3, 0][i], sBegin, sEnd, 480, 470, y, color);
}).join('\n');
const spiLabels = rises.filter((_, i) => i % 8 === 0).map(([cycle], i) =>
  text(stamp(cycle), 348, ['9F command', ...reply.slice(1).map(byte => byte + ' reply')][i], 'small')).join('\n');

function memoryCells() {
  return reload.map((cycle, i) => {
    const at = scale(cycle, reload[0], reload.at(-1), 30, 17);
    animate('word' + i, `0%,${at}%{opacity:0}${(at + 0.1).toFixed(2)}%,98%{opacity:1}100%{opacity:0}`);
    const x = 68 + i * 13;
    return box(x, 237, 9, 15, i < 7 ? '#97724c' : '#22343e', '#475b64', 2) +
      `<g class="word${i}" opacity="0">${box(x, 237, 9, 15, mint, 'none', 2)}</g>`;
  }).join('');
}
const cells = memoryCells();
const cursors = cursor('uartSweep', 52, 387, 260, 55, 3, 24, amber) +
  cursor('spiSweep', 480, 357, 470, 126, 54, 92, mint);
const uartBits = [...uartFrame].map((bit, i) =>
  text(scale(uartStart + 8 + i * 16, uBegin, uEnd, 52, 260), 402, bit, 'mono', amber, 'middle')).join('');
const stages = [
  [32, 283, 'sending', amber, 'UART', 'Send “A” on pad 0'],
  [325, 343, 'loading', blue, 'RECONFIGURE', 'Pause · set CSRs · write SRAM'],
  [678, 290, 'reading', mint, 'SPI FLASH', 'Run · read JEDEC ID'],
].map(([x, width, cls, color, name, subtitle]) =>
  box(x, 89, width, 62, '#16242d', '#30434e') +
  `<g class="${cls}" opacity="0">${box(x, 89, width, 62, '#20323a', color)}</g>` +
  text(x + 14, 111, name, 'label', color) + text(x + 14, 136, subtitle)).join('\n');

const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="586" viewBox="0 0 1000 586" role="img" aria-labelledby="title desc">
<title id="title">One ASIC switches from UART to SPI</title>
<desc id="desc">One simulated core sends ASCII A on pad 0. The host pauses the polling loop, sets SPI registers and replaces a seven-word UART program with thirteen SPI words in the same SRAM. After resume pad 0 sends the SPI command 9F and the flash returns ID 85 60 17. Pin transitions and memory writes are sampled from one RTL run.</desc>
<style>
text{font-family:system-ui,sans-serif} text:not([fill]){fill:#e9efec}
.title{font-size:32px;font-weight:680}.body{font-size:16px}.small{font-size:13px}
.label,.mono{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:14px}.label{font-weight:bold;letter-spacing:1px}
.trace{fill:none;stroke-width:2;stroke-linejoin:round}.grid{stroke:#2c404b;stroke-dasharray:2 4}
@media (prefers-reduced-motion:no-preference){${motion.join('\n')}}
</style>
${box(1, 1, 998, 584, '#101b23', '#30434e', 16)}
${text(32, 43, 'One ASIC, from UART to SPI', 'title')}
${text(32, 69, 'The host changes the program and pin routing. The shifter, FIFO and timer serve both protocols.', 'body', '#bdcbd2')}
${text(32, 104, 'OCaml spec → program + CSRs', 'mono', blue)}
${text(352, 104, 'Rust host → PIO host bus', 'mono', blue)}
${text(658, 104, 'ASIC → protocol pins', 'mono', mint)}
<path d="M292 99h40m-5 -4 5 4-5 4M584 99h52m-5 -4 5 4-5 4" fill="none" stroke="#58727f"/>
<g transform="translate(0 40)">
${stages}
${box(32, 167, 936, 110, '#14212a', '#405563')}
${text(52, 194, '256 × 64 CONTROL SRAM', 'label', blue)}
${text(52, 220, 'UART 7 words → SPI 13 words')}
${cells}
<path d="M306 220h48m-7 -5 7 5-7 5" fill="none" stroke="#8da4ad" stroke-width="2"/>
${text(376, 194, '64-BIT VLIW SEQUENCER', 'label', blue)}
${text(376, 220, 'UART PC 2  /  SPI PC 3', 'mono')}
${text(376, 246, 'Both issue the same word.', 'small', '#bdcbd2')}
<path d="M612 220h45m-7 -5 7 5-7 5" fill="none" stroke="#8da4ad" stroke-width="2"/>
${text(677, 194, 'IN ONE CORE CLOCK', 'label', blue)}
${text(677, 220, 'Load shifter · pop TX FIFO')}
${text(677, 246, 'Start timer 0 in periodic mode', 'body')}
${box(32, 296, 308, 205, '#13212a', '#405563')}
${text(52, 325, 'UART  /  TX on pad 0', 'body', amber)}
${text(52, 350, '8N1 · least-significant bit first', 'small')}
${Array.from({length:11}, (_, i) => `<path class="grid" d="M${scale(uartStart + 16 * i, uBegin, uEnd, 52, 260)} 407v29"/>`).join('')}
${uartBits}${uartPlot}
${text(52, 471, 'Start 0 · data 41 hex · stop 1', 'mono')}
${box(356, 296, 612, 205, '#13212a', '#405563')}
${text(380, 325, 'SPI  /  MOSI on the same pad 0', 'body', mint)}
${spiLabels}
${rises.filter((_, i) => i % 8 === 0).map(([cycle]) => `<path class="grid" d="M${stamp(cycle)} 356v128"/>`).join('')}
${spiPlot}${cursors}
${text(32, 527, 'Digital RTL capture · each scope has its own playback scale', 'small', '#bdcbd2')}
${text(968, 527, 'RX FIFO → host   85 60 17', 'mono', mint, 'end')}
</g>
</svg>
`;
writeFileSync(local('../../docs/architecture/protocol-switch.svg'), svg);

// The interactive viewer consumes the very same checked pin transitions.
writeFileSync(local('protocol-switch.json'), JSON.stringify({
  uartStart, spiStart, spiEnd, uart, spi, reload
}) + '\n');
