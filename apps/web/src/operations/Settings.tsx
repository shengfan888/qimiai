import { useEffect, useRef, useState } from 'react';
import { Download, Plus, ShieldCheck } from 'lucide-react';
import { text, type Success } from '../../../../packages/workbench/src/api';
import { useResource, useRuntime } from '../../../../packages/workbench/src/runtime';
import { Collection, Dialog, ErrorNotice, Form, Header, MutationButton, QueryState, Status, date } from '../../../../packages/workbench/src/ui';
import { ShellSwitchSection } from '../../../../packages/app/src/transition/ShellSwitch';

type DeviceRegistration = Success<'/v1/devices', 'post'>;
type EmailPreference = Success<'/v1/notifications/email-preference'>;
type DeviceCredential = { account_id: string; device_id: string; token: string; expires_at: string };

export function Settings() {
  const { api, actor } = useRuntime();
  const [registering, setRegistering] = useState(false);
  const [credential, setCredential] = useState<DeviceCredential>();
  const [downloaded, setDownloaded] = useState(false);
  const [downloadError, setDownloadError] = useState<unknown>();
  const consumed = useRef(false);
  const objectURL = useRef<string | undefined>(undefined);
  useEffect(() => () => { if (objectURL.current) URL.revokeObjectURL(objectURL.current); }, []);

  function downloadCredential() {
    if (!credential || consumed.current) return;
    consumed.current = true;
    setDownloadError(undefined);
    try {
      const blob = new Blob([JSON.stringify(credential, null, 2) + '\n'], { type: 'application/json' });
      const url = URL.createObjectURL(blob);
      objectURL.current = url;
      const link = document.createElement('a');
      link.href = url;
      link.download = `fde-device-${credential.device_id}.json`;
      document.body.appendChild(link);
      link.click();
      link.remove();
      setCredential(undefined);
      setDownloaded(true);
      window.setTimeout(() => { URL.revokeObjectURL(url); if (objectURL.current === url) objectURL.current = undefined; }, 1000);
    } catch (error) {
      consumed.current = false;
      if (objectURL.current) { URL.revokeObjectURL(objectURL.current); objectURL.current = undefined; }
      setDownloadError(error);
    }
  }

  return <>
    <Header title="账号与设备" description="查看当前身份，管理本机访问凭据和通知偏好。"
      actions={<button className="btn btn-primary" onClick={() => { setRegistering(true); setDownloaded(false); }}><Plus className="i" />登记设备</button>} />
    <section className="form-section"><div><h2 className="form-section-title">当前身份</h2><p className="form-section-desc">组织登录提供的账户信息。</p></div>
      <dl className="dl"><div><dt>显示名称</dt><dd>{actor.display_name}</dd></div><div><dt>身份</dt><dd>{actor.is_admin ? '内部管理员' : '内部成员'}</dd></div><div><dt>账户编号</dt><dd className="mono">{actor.id}</dd></div></dl>
    </section>
    <section className="stack"><div className="row"><h2 className="form-section-title">已登记设备</h2><ShieldCheck className="i text-3" /></div>
      {downloaded && <p className="alert" role="status">凭据下载已发起，此页面已清除凭据。请在本机应用中选择该文件导入。</p>}
      <Collection path="/v1/devices" columns={[
        { label: '设备', render: row => <div><strong>{text(row, 'name')}</strong><p className="cell-sub mono">{row.id}</p></div> },
        { label: '有效期', render: row => date(row.expires_at) },
        { label: '状态', render: row => <span className="badge">{row.revoked ? '已撤销' : Date.parse(text(row, 'expires_at')) <= Date.now() ? '已过期' : '有效'}</span> },
        { label: '操作', render: row => row.revoked ? '—' : <MutationButton label="撤销设备" path={`/v1/devices/${row.id}`}
          options={{ method: 'DELETE', revision: row.revision }} confirm="撤销后，该设备的访问凭据立即失效。需要再次连接时须重新登记。" /> },
      ]} />
    </section>
    <EmailSettings />
    <ShellSwitchSection />
    {registering && <Dialog title="登记设备" onClose={() => setRegistering(false)}><Form label="登记并生成凭据" onCancel={() => setRegistering(false)}
      description="为你的本机应用生成独立访问凭据。登记成功后可以下载一次，随后在本机应用中手动导入。"
      fields={[{ name: 'name', label: '设备名称', required: true, maxLength: 100 }]}
      onSave={async values => {
        const result = await api.write<DeviceRegistration>('/v1/devices', { name: values.name });
        consumed.current = false;
        setCredential({ account_id: actor.id, device_id: result.id, token: result.token, expires_at: result.expires_at });
        setDownloadError(undefined);
        setRegistering(false);
      }} /></Dialog>}
    {credential && <Dialog title="保存本机连接凭据" onClose={() => { consumed.current = true; setCredential(undefined); }}>
      <div className="stack"><p>凭据仅在本次登记后提供。关闭后无法再次下载；如有需要，可撤销设备并重新登记。</p>
        <p className="text-2">有效期至 {date(credential.expires_at)}。在本机应用中导入此文件；页面不会自动写入钥匙串。</p>
        <ErrorNotice error={downloadError} />
        <div className="row"><button className="btn btn-primary" onClick={downloadCredential}><Download className="i" />下载连接凭据</button>
          <button className="btn" onClick={() => { consumed.current = true; setCredential(undefined); }}>关闭并清除</button></div>
      </div>
    </Dialog>}
  </>;
}

function EmailSettings() {
  const { api } = useRuntime();
  const q = useResource<EmailPreference>('/v1/notifications/email-preference');
  return <section className="form-section"><div><h2 className="form-section-title">邮件摘要</h2>
    <p className="form-section-desc">自愿订阅每日摘要，仅包含当前可见的未读通知和待办数量，不包含客户名称、消息正文或项目明细。</p></div>
    <QueryState query={q}>{preference => <div className="stack">
      <div className="row"><Status value={preference.delivery_status} /><span className="text-2">{preference.enabled ? '已选择订阅' : '未订阅'}</span></div>
      {preference.delivery_status === 'disabled' && <p className="hint">邮件摘要服务尚未启用，你的订阅选择会保存。</p>}
      {preference.delivery_status === 'not_configured' && <p className="hint">邮件投递尚未配置完成，当前不会发送摘要。</p>}
      <Form key={preference.revision} label="保存通知偏好" fields={[
        { name: 'enabled', label: '接收每日邮件摘要', type: 'checkbox', initial: preference.enabled,
          hint: '发送到当前身份已验证的邮箱；你可以随时取消订阅。摘要按 UTC 日汇总。' },
      ]} onSave={values => api.write('/v1/notifications/email-preference', { enabled: values.enabled === true }, { method: 'PUT', revision: preference.revision })} />
    </div>}</QueryState>
  </section>;
}
