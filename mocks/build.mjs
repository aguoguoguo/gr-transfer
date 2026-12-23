// Puts the sample photos inside the mock so it is one file. Usage: node build.mjs
import fs from 'node:fs';
const ids='342 057 133 281 331 322 171 308 274 111 276 376 195 263 212 369 164 129 203 299 364 390 242'.split(' ');
const p=ids.map(i=>'data:image/jpeg;base64,'+fs.readFileSync(new URL(`img/${i}.jpg`,import.meta.url),'base64'));
const out=fs.readFileSync(new URL('v1.src.html',import.meta.url),'utf8').replace('/*PHOTOS*/[]',()=>JSON.stringify(p));
fs.writeFileSync(new URL('v1.html',import.meta.url),out);
console.log(out.length);
