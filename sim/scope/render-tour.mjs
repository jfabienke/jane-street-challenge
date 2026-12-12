// Render a silent, 18-second overview from render-switch.mjs's checked RTL trace.
// Requires Node.js 20+, rsvg-convert and FFmpeg with libx264.
import { readFileSync } from 'node:fs';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';

const local = path => new URL(path, import.meta.url);
const { uartStart, spiStart, spiEnd, uart, spi, reload } =
  JSON.parse(readFileSync(local('protocol-switch.json'), 'utf8'));
const program = readFileSync(local('../../compiler/proto-asm/examples/spi_flash.hex'), 'utf8').trim().split(/\s+/);
assert.equal(program.length, reload.length);
const value = (events, t, pin) => events.findLast(([c]) => c <= t)[1][pin];
const bits = Array.from({length: 10}, (_, i) => value(uart, uartStart + i*16 + 8, 2));
const edges = spi.filter(([t, s], i) => t >= spiStart && t < spiEnd && s[1] === '1' && spi[i-1][1][1] === '0');
const bytes = pin => edges.map(([,s]) => s[pin]).join('').match(/.{8}/g)
  .map(b => parseInt(b, 2).toString(16).toUpperCase().padStart(2, '0'));
const fields = [bytes(2)[0], ...bytes(3).slice(1)];
assert.equal(bits.join(''), '0100000101');
assert.deepEqual(fields, ['9F','85','60','17']);

const ink = '#eaf2f4', grey = '#a4b7c6', amber = '#ffc074', mint = '#73e6c6', blue = '#9fbfff';
const rect = (x,y,w,h,fill,r=0) => `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}" fill="${fill}"/>`;
const text = (x,y,s,size=24,color=ink,weight=400,anchor='start') =>
  `<text x="${x}" y="${y}" font-family="sans-serif" font-weight="${weight}" font-size="${size}" fill="${color}" text-anchor="${anchor}">${s}</text>`;
const ramp = (t,a,b) => Math.min(1,Math.max(0,(t-a)/(b-a)));

function frame(t) {
  const phase = t < 5 ? 0 : t < 10 ? 1 : 2;
  const color = [amber,blue,mint][phase];
  const titles = ['Send a UART character', 'Replace the program without reset', 'Read a flash ID on the same pins'];
  const notes = ['Pad 0 sends the letter A, least significant bit first.',
    'The host pauses the sequencer and writes one 64-bit instruction at a time.',
    'The shifter sends the command on pad 0 and samples the reply on pad 5.'];
  const foot = ['One instruction loads the shifter, pops the FIFO and starts the timer.',
    'The SPI program reuses that same instruction at address 3.',
    'During this read, the timer block also timestamps a separate edge on pad 7.'];
  let s = rect(0,0,1280,720,'#0c1821') + text(60,63,'ProtoSeq',30,mint,700)
    + text(1220,62,'RTL SIMULATION    /    0'+(phase+1)+'   OF   03',19,grey,600,'end')
    + text(60,152,titles[phase],49,ink,700) + text(61,205,notes[phase],26,grey)
    + rect(60,250,1160,330,'#152633',18);
  const x = f => 240+f*932;
  const wave = (events,pin,y,a,b,h,c) => {
    const yAt = level => level === '1' ? y : y+h;
    let d = 'M240 '+yAt(value(events,a,pin));
    for (const [time,levels] of events) if (a < time && time < b)
      d += 'H'+x((time-a)/(b-a))+'V'+yAt(levels[pin]);
    return `<path d="${d}H1172" fill="none" stroke="${c}" stroke-width="3.5" stroke-linejoin="round"/>`;
  };
  if (phase === 1) {
    const tick = reload[0] + ramp(t,5.6,9.3)*(reload.at(-1)-reload[0]);
    const n = reload.filter(c => c <= tick).length;
    s += text(100,313,'CONTROL SRAM',21,blue,700)
      + text(1175,313,n+' / '+reload.length+' words',24,ink,500,'end');
    reload.forEach((c,i) => {
      const px = 100+i*84;
      s += rect(px,354,68,88,c<=tick ? blue : '#304354',8)
        + text(px+34,408,i,24,c<=tick ? '#0c1821' : grey,700,'middle');
    });
    s += text(100,523,'Write '+(n-1),24,grey) + text(259,524,'0x'+program[n-1].toUpperCase(),31,blue,700)
      + text(1175,523,'Core clock '+reload[n-1],23,grey,400,'end');
  } else {
    const progress = phase === 0 ? ramp(t,0.65,4.35) : ramp(t,10.6,16.9);
    if (phase === 0) {
      bits.forEach((b,i) => {
        s += rect(x(i/10),295,1,209,'#39505e')
          + text(x((i+.5)/10),333,b,28,progress*10>i ? amber : grey,600,'middle')
          + text(x((i+.5)/10),517,i===0?'Start':i===9?'Stop':'D'+(i-1),20,grey,400,'middle');
      });
      s += text(100,418,'TX   0',23,amber,600) + wave(uart,2,372,uartStart,uartStart+160,78,amber);
    } else {
      fields.forEach((b,i) => {
        const pos = x((edges[i*8][0]-spiStart)/(spiEnd-spiStart));
        s += rect(pos,316,1,230,'#3b505f') + text(pos+8,302,(i?'RX  ':'TX  ')+'0x'+b,23,i?amber:mint,700);
      });
      ['MOSI   0','SCK     4','MISO   5','CS#     6'].forEach((label,i)=>{
        const c = [mint,blue,amber,grey][i];
        s += text(96,359+60*i,label,22,c,600) + wave(spi,[2,1,3,0][i],330+60*i,spiStart,spiEnd,31,c);
      });
    }
    s += rect(x(progress)-1,316,3,228,ink) + rect(x(progress)-5,312,11,11,ink,5);
  }
  s += text(61,647,foot[phase],25) + rect(60,687,1160,4,'#314450') + rect(60,687,1160*t/18,4,color);
  return `<svg xmlns="http://www.w3.org/2000/svg" width="1280" height="720">${s}</svg>`;
}

const fps = 20;
const target = fileURLToPath(local('../../docs/architecture/protocol-switch.mp4'));
const ffmpeg = spawn('ffmpeg', ['-y','-loglevel','error','-f','image2pipe','-framerate',String(fps),
  '-i','pipe:0','-c:v','libx264','-pix_fmt','yuv420p','-crf','17','-movflags','+faststart',target],
  { stdio: ['pipe','ignore','inherit'] });
const done = once(ffmpeg,'close');
for (let i=0; i<fps*18; i++) {
  const png = execFileSync('rsvg-convert', { input: frame(i/fps) });
  if (!ffmpeg.stdin.write(png)) await once(ffmpeg.stdin, 'drain');
}
ffmpeg.stdin.end();
assert.equal((await done)[0], 0);
console.log('Wrote', target);
