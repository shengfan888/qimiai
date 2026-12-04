import {expect,test,type Page} from '@playwright/test';
import {readFile} from 'node:fs/promises';

test('多标签 CSRF 恢复、权限变化草稿保全与失效会话清屏',async({browser})=>{
 test.skip(!process.env.FDE_E2E_LOCAL,'需要真实本地 OIDC 与独立 UI 数据库');
 const fixture=JSON.parse(await readFile('.local/browser/project.json','utf8')) as {projectID:string;conversationID:string};
 // A separate real OIDC session: revoking this test must not revoke fixture sessions.
 const context=await browser.newContext();const page=await context.newPage();
 try{
  await page.goto('http://localhost:5173');await page.getByRole('link',{name:'使用组织账号登录'}).click();await page.locator('#username').fill('internal');await page.locator('#password').fill('fde-local-internal-only');await page.locator('#kc-login').click();await page.waitForURL('http://localhost:5173/');
  await page.goto('http://localhost:5173/#/settings');
  const preferenceRead=page.waitForResponse(r=>new URL(r.url()).pathname==='/v1/notifications/email-preference'&&r.request().method()==='GET');
  await page.getByRole('button',{name:'保存通知偏好'}).click();expect((await preferenceRead).ok()).toBeTruthy();
  await expect(page.getByRole('button',{name:'保存通知偏好'})).toBeEnabled();
  const second=await context.newPage();await second.goto('http://localhost:5173/#/settings');
  await second.evaluate(async()=>{const r=await fetch('/v1/auth/csrf?surface=internal',{credentials:'include'});if(!r.ok)throw new Error('CSRF rotation failed');});
  const writes:{status:number;key:string|undefined}[]=[];
  page.on('response',r=>{if(new URL(r.url()).pathname==='/v1/notifications/email-preference'&&r.request().method()==='PUT')writes.push({status:r.status(),key:r.request().headers()['idempotency-key']});});
  const saved=page.waitForResponse(r=>new URL(r.url()).pathname==='/v1/notifications/email-preference'&&r.request().method()==='PUT'&&r.status()===200);
  await page.getByRole('button',{name:'保存通知偏好'}).click();await saved;expect(writes.map(r=>r.status)).toEqual([403,200]);expect(writes[0].key).toBe(writes[1].key);
  await page.goto(`http://localhost:5173/#/projects/${fixture.projectID}/conversations/${fixture.conversationID}`);const draft='权限重新核验后仍保留的未发送文字。';await page.getByLabel('消息内容').fill(draft);
  const revalidated=page.waitForResponse(r=>new URL(r.url()).pathname==='/v1/auth/me');
  const changed=await second.evaluate(async({projectID})=>{const [me,project,csrf]=await Promise.all([fetch('/v1/auth/me?surface=internal').then(r=>r.json()),fetch(`/v1/projects/${projectID}`).then(r=>r.json()),fetch('/v1/auth/csrf?surface=internal').then(r=>r.json())]);const r=await fetch(`/v1/projects/${projectID}/members/${me.id}`,{method:'PUT',credentials:'include',headers:{'Content-Type':'application/json','X-CSRF-Token':csrf.csrf_token,'Idempotency-Key':crypto.randomUUID(),'If-Match':String(project.revision)},body:JSON.stringify({role:'owner',active:true})});return r.status;},fixture);
  expect(changed).toBe(200);await revalidated;await expect(page.getByLabel('消息内容')).toHaveValue(draft);await expect(page.getByText('未发送文字已在本标签页恢复。权限变化后，附件和对象引用需要重新选择。')).toBeVisible();
  const loggedOut=await second.evaluate(async()=>{const csrf=await fetch('/v1/auth/csrf?surface=internal').then(r=>r.json());const r=await fetch('/v1/auth/logout?surface=internal',{method:'POST',credentials:'include',headers:{'X-CSRF-Token':csrf.csrf_token}});return r.status;});expect(loggedOut).toBe(200);
  await expect(page.getByRole('link',{name:'使用组织账号登录'})).toBeVisible();await expect(page.locator('[aria-label="主导航"]').first()).not.toBeVisible();await expect(page.getByLabel('消息内容')).not.toBeVisible();
 }finally{await context.close();}
});
