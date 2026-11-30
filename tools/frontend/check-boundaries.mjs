import {readdir,readFile} from 'node:fs/promises';
async function files(dir){const entries=await readdir(dir,{withFileTypes:true});return(await Promise.all(entries.map(e=>e.isDirectory()?files(`${dir}/${e.name}`):`${dir}/${e.name}`))).flat();}
const failures=[];
for(const file of [...await files('apps/portal/src'),...await files('packages/workbench/src')]){
 const source=await readFile(file,'utf8');
 if(/from\s+['"][^'"]*apps\/web|from\s+['"][^'"]*web\/src/.test(source))failures.push(`${file}: internal application import`);
 if(/localStorage\.(setItem|getItem)\([^)]*(?:token|session|message|project)/i.test(source))failures.push(`${file}: sensitive persistent browser cache`);
}
if(failures.length){throw new Error(failures.join('\n'));}console.log('Portal imports and browser storage boundaries passed.');
