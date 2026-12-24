// Puts the sample photos inside v2 so it is one file. Usage: node mocks/build-v2.mjs
import fs from 'node:fs';
const ids='342 1015 57 133 281 331 322 171 274 1039 111 276 376 203 212 369 164 1043 299 364 390 1025'.split(' ');
const p=ids.map(i=>'data:image/webp;base64,'+fs.readFileSync(new URL(`img2/${i}.webp`,import.meta.url),'base64'));
const out=fs.readFileSync(new URL('v2.src.html',import.meta.url),'utf8').replace('/*PHOTOS*/[]',()=>JSON.stringify(p));
fs.writeFileSync(new URL('v2.html',import.meta.url),out);
console.log(Math.round(out.length/1000)+' KB');
