import {chromium} from '@playwright/test';
import {mkdir,chmod,writeFile} from 'node:fs/promises';
import {spawnSync} from 'node:child_process';
if(!process.env.FDE_DATABASE_URL?.includes('/fde_test_ui'))throw new Error('Dedicated UI database required');
await mkdir('.local/browser',{recursive:true,mode:0o700});
const browser=await chromium.launch({channel:process.env.FDE_E2E_BROWSER_CHANNEL||'chrome',headless:true});
try {
 for(const [surface,port,user,password] of [['internal',5173,'internal','fde-local-internal-only'],['portal',5174,'customer','fde-local-customer-only']]){
  const context=await browser.newContext({viewport:{width:1440,height:1000}});const page=await context.newPage();
  page.on('pageerror',e=>console.error('Page error',e.message));
  await page.goto(`http://localhost:${port}`);
  await page.getByRole('link',{name:'使用组织账号登录'}).click();
  await page.locator('#username').fill(user);await page.locator('#password').fill(password);await page.locator('#kc-login').click();
  await page.waitForURL(`http://localhost:${port}/`);
  const me=await page.request.get(`http://localhost:${port}/v1/auth/me?surface=${surface}`);if(!me.ok())throw new Error(`Identity HTTP ${me.status()}`);
  const identity=await me.json();
  if(surface==='internal'){
   const prepared=spawnSync('.venv/bin/python',['tools/frontend/seed-ui-admin.py',identity.id],{encoding:'utf8',env:process.env});
   if(prepared.status!==0)throw new Error(prepared.stderr||prepared.stdout);await page.reload();
  }
  await page.locator('[aria-label="主导航"]').first().waitFor(); // 内部旧界面标在 <aside>，门户和新界面标在 <nav>
  const path=`.local/browser/${surface}.json`;await context.storageState({path});await chmod(path,0o600);
  await page.screenshot({path:`.local/browser/${surface}-initial.png`,fullPage:true});
  console.log(`${surface}: real OIDC login and authenticated UI ready`);await context.close();
 }
} finally {await browser.close();}
