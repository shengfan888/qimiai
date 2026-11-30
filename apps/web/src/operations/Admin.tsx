import { useState, type ReactNode } from 'react';
import { Plus, RefreshCw } from 'lucide-react';
import { text, type Row, type Success } from '../../../../packages/workbench/src/api';
import { route, useCollection, useResource, useRuntime } from '../../../../packages/workbench/src/runtime';
import { Collection, Dialog, Empty, ErrorNotice, Form, Header, Loading, QueryState, Status, Table, date, size } from '../../../../packages/workbench/src/ui';
import { ProjectPicker } from './shared';

type OperationsStatus = Success<'/v1/admin/status'>;

export function Admin() {
  const { actor } = useRuntime();
  if (!actor.is_admin) return <Empty title="此页面仅对管理员开放" detail="请从项目页面查看你获准的工作内容。" />;
  return <AdminContent />;
}

function AdminContent() {
  const { api } = useRuntime();
  const [tab, setTab] = useState<'orgs' | 'people' | 'status'>('orgs');
  const [creating, setCreating] = useState(false);
  return <>
    <Header title="组织与运行" description="管理客户组织，查看内部成员选项与服务运行状态。"
      actions={tab === 'orgs' && <button className="btn btn-primary" onClick={() => setCreating(true)}><Plus className="i" />新建客户组织</button>} />
    <div className="tabs" role="tablist" aria-label="管理内容">
      {([['orgs', '客户组织'], ['people', '内部成员'], ['status', '运行状态']] as const).map(([key, label]) =>
        <button key={key} className="tab" role="tab" aria-selected={tab === key} onClick={() => setTab(key)}>{label}</button>)}
    </div>
    {tab === 'orgs' && <Collection path="/v1/customer-orgs" columns={[
      { label: '客户组织', render: row => <strong>{text(row, 'name')}</strong> },
      { label: '组织编号', render: row => <span className="mono text-3">{row.id}</span> },
    ]} />}
    {tab === 'people' && <InternalMembers />}
    {tab === 'status' && <RuntimeStatus />}
    {creating && <Dialog title="新建客户组织" onClose={() => setCreating(false)}><Form label="新建客户组织" onCancel={() => setCreating(false)}
      fields={[{ name: 'name', label: '组织名称', required: true, maxLength: 200 }]}
      onSave={async values => { await api.write('/v1/customer-orgs', values); setCreating(false); }} /></Dialog>}
  </>;
}

function InternalMembers() {
  const [project, setProject] = useState<Row>();
  return <section className="stack"><ProjectPicker value={project} onChange={setProject} />
    {project ? <MemberDirectory key={project.id} projectID={project.id} /> : <Empty title="选择一个项目" detail="查看可加入该项目的有效内部身份。成员角色在项目设置中调整。" />}
  </section>;
}

function MemberDirectory({ projectID }: { projectID: string }) {
  const q = useCollection<Row>(`/v1/projects/${projectID}/member-options?purpose=membership&kind=internal`);
  const [filter, setFilter] = useState('');
  const members = q.data?.pages.flatMap(page => page.items) || [];
  return <div className="stack"><div className="toolbar"><label className="input"><input aria-label="筛选已加载的内部成员" placeholder="按显示名称筛选" value={filter} onChange={e => setFilter(e.target.value)} /></label>
    <span className="grow" /><a className="btn" href={route(`/projects/${projectID}/settings`)}>打开项目成员设置</a></div>
    {q.isPending ? <Loading /> : q.error ? <ErrorNotice error={q.error} retry={() => void q.refetch()} /> : <Table items={members.filter(member => text(member, 'display_name').toLocaleLowerCase().includes(filter.toLocaleLowerCase()))} columns={[
      { label: '内部成员', render: row => <strong>{text(row, 'display_name')}</strong> },
      { label: '账户编号', render: row => <span className="mono text-3">{row.id}</span> },
      { label: '当前项目角色', render: row => row.active ? <Status value={row.role} /> : <span className="text-3">当前项目资格未启用</span> },
    ]} />}
    {q.hasNextPage && <button className="btn" disabled={q.isFetchingNextPage} onClick={() => void q.fetchNextPage()}>{q.isFetchingNextPage ? '加载中…' : '加载更多成员'}</button>}
  </div>;
}

function RuntimeStatus() {
  const q = useResource<OperationsStatus>('/v1/admin/status');
  return <section className="stack"><div className="row"><h2 className="form-section-title">运行状态</h2><span className="grow" /><button className="btn" disabled={q.isFetching} onClick={() => void q.refetch()}><RefreshCw className="i" />{q.isFetching ? '正在刷新…' : '刷新状态'}</button></div>
    <QueryState query={q}>{status => <>
      <p className="hint">统计时间：{date(status.sampled_at)}。以下汇总来自持久记录；设备观测超过 {status.client_telemetry.freshness_seconds} 秒后标为过期。</p>
      <div className="stats">
        <div className="stat"><p className="stat-label">死信作业</p><strong className="stat-value num">{status.job_queue.dead_count}</strong></div>
        <div className="stat"><p className="stat-label">待分发事件</p><strong className="stat-value num">{status.outbox_pending}</strong></div>
        <div className="stat"><p className="stat-label">执行等待人工</p><strong className="stat-value num">{status.executions.waiting_for_person_count}</strong></div>
        <div className="stat"><p className="stat-label">近期在线设备</p><strong className="stat-value num">{status.devices.online_count}</strong></div>
      </div>
      {status.deployment_fenced && <p className="alert alert-warn">当前服务配置与持久运行代次不一致，或尚无运行代次；外部执行受限制。</p>}
      <Facts values={[
        ['恢复模式', status.runtime_generation == null ? '持久状态未登记' : status.recovery_mode ? '已开启，外部执行受限' : '未开启'],
        ['服务配置 / 持久代次', `${status.generation} / ${status.runtime_generation ?? '未登记'}`],
        ['最早未完成作业', date(status.job_queue.oldest_unfinished_at)],
        ['过期作业租约', status.job_queue.expired_lease_count], ['等待重试作业', status.job_queue.retry_wait_count],
        ['最早待分发事件', date(status.events.oldest_pending_at)],
        ['最早待分发等待', seconds(status.events.oldest_pending_age_seconds, '当前无待分发事件')],
        ['最近一次分发延迟', seconds(status.events.last_dispatch_delay_seconds, '尚无样本')],
      ]} />
      <h3 className="form-section-title">持久作业</h3>
      {Object.keys(status.jobs).length ? <Table items={Object.entries(status.jobs).map(([state, count]) => ({ id: state, state, count }))} columns={[
        { label: '状态', render: row => <Status value={row.state} /> }, { label: '数量', numeric: true, render: row => String(row.count) },
      ]} /> : <Empty title="暂无处理作业" detail="实际作业产生后，这里会显示各状态数量。" />}
      <h3 className="form-section-title">执行观测</h3>
      <Facts values={[
        ['已登记执行', status.executions.registered_count], ['等待人工操作', status.executions.waiting_for_person_count],
        ['工作区变化待确认', status.executions.needs_confirmation_count], ['结果未知', status.executions.unknown_count],
        ['最近执行观测', date(status.executions.last_observed_at)],
      ]} />
      <DeviceObservations devices={status.devices} />
      <h3 className="form-section-title">提供方能力报告</h3>
      <p className="hint">这是登记设备的报告，时效为 {status.provider_reports.freshness_hours} 小时；不能据此认定设备在线或服务器已核验 CLI 版本矩阵。</p>
      <Facts values={[
        ['已登记报告', status.provider_reports.registered_count], ['时效内报告', status.provider_reports.fresh_count],
        ['过期报告', status.provider_reports.stale_count], ['已停用报告', status.provider_reports.inactive_count],
        ['缺少启动能力', status.provider_reports.missing_capability_count],
      ]} />
      <Table items={status.provider_reports.items} columns={[
        { label: '提供方 / CLI 版本', render: row => `${text(row, 'provider')} / ${text(row, 'cli_version')}` },
        { label: '设备', render: row => <code>{text(row, 'device_id').slice(-8)}</code> },
        { label: '报告状态', render: row => ({ reported: '已报告', stale: '已过期', inactive: '已停用', missing_capability: '缺少启动能力' }[text(row, 'report_state')] || text(row, 'report_state')) },
        { label: '能力数', numeric: true, render: row => String(row.capability_count) },
        { label: '报告时间', render: row => date(row.reported_at) },
      ]} />
      {status.provider_reports.has_more && <p className="hint">此处显示最近 100 份报告；统计数量覆盖全部已登记记录。</p>}
      <h3 className="form-section-title">同步登记与游标</h3>
      <Facts values={[
        ['已登记目录', status.sync.registered_roots_count], ['有效目录', status.sync.active_roots_count],
        ['游标落后目录', status.sync.lagging_roots_count], ['需要重建基线', status.sync.baseline_required_count],
        ['已登记但未回传结果的操作', status.sync.operations_without_result_count],
        ['最早未回传结果操作', date(status.sync.oldest_operation_without_result_at)],
        ['当前已报告的持久冲突记录', status.sync.conflict_count ?? (status.sync.conflict_status === 'stale' ? '报告已过期' : '未上报')],
        ['冲突计数报告：当前 / 过期 / 未上报设备', `${status.sync.conflict_reported_device_count} / ${status.sync.conflict_stale_device_count} / ${status.sync.conflict_unreported_device_count}`],
        ['计数内最早报告 / 时效截止', status.sync.conflict_oldest_report_at ? `${date(status.sync.conflict_oldest_report_at)} / ${reportExpires(status.sync.conflict_oldest_report_at, status.client_telemetry.freshness_seconds)}` : '没有当前报告'],
      ]} />
      <Table items={status.sync.items} columns={[
        { label: '目录 / 设备', render: row => <span className="mono">{row.id.slice(-8)} / {text(row, 'device_id').slice(-8)}</span> },
        { label: '客户端确认 / 服务端游标', render: row => `${row.accepted_cursor} / ${row.server_cursor ?? '未登记'}` },
        { label: '保留起点', render: row => String(row.minimum_cursor ?? '未登记') },
        { label: '基线', render: row => row.baseline_ready ? '已确认' : '待确认' },
        { label: '最后更新', render: row => date(row.updated_at) },
      ]} />
      <p className="hint">冲突计数仅合计有效设备的当前报告，包含各设备当前账号保留的历史冲突记录，不代表未解决冲突；过期与未知不计为零。操作登记不证明本地仍有积压；当前队列请查看设备报告。{status.sync.has_more ? '此处显示最近更新的 100 个目录。' : ''}</p>
      <h3 className="form-section-title">录制登记与采集缺口</h3>
      <Facts values={[
        ['已登记会话 / 轨道', `${status.capture.registered_sessions_count} / ${status.capture.registered_tracks_count}`],
        ['最后报告为活动的会话 / 录制轨道', `${status.capture.sessions_reported_active_count} / ${status.capture.tracks_reported_recording_count}`],
        ['已记录缺口 / 轨道时长合计', `${status.capture.reported_gaps_count} / ${milliseconds(status.capture.reported_gap_track_milliseconds)}`],
        ['已登记但未云确认片段', status.capture.unconfirmed_registered_segments_count],
        ['这些片段的登记字节数', size(status.capture.unconfirmed_registered_bytes)],
        ['这些片段的轨道时长合计', milliseconds(status.capture.unconfirmed_registered_track_milliseconds)],
        ['已登记损坏片段', status.capture.corrupt_registered_segments_count],
        ['最早未云确认片段', date(status.capture.oldest_unconfirmed_registered_at)],
      ]} />
      <p className="hint">录制登记可能早于当前设备状态；跨轨道时长会重叠。它不代表本地待上传总时长，后者以设备上报的可上传片段区间并集为准。</p>
      <h3 className="form-section-title">今日模型调用</h3>
      <p className="hint">统计窗口从 {date(status.model_usage.window_start)} 开始，按 UTC 日划分；仅统计调用账本。</p>
      <Facts values={[
        ['调用次数', status.model_usage.invocation_count], ['已发送未结束', status.model_usage.sent_count],
        ['已完成', status.model_usage.succeeded_count], ['结果未知', status.model_usage.unknown_count], ['已人工对账', status.model_usage.reconciled_count],
        ['已报告输入 tokens', tokens(status.model_usage.prompt)], ['已报告输出 tokens', tokens(status.model_usage.completion)],
        ['已报告总 tokens', tokens(status.model_usage.total)],
      ]} />
      <h3 className="form-section-title">原件存储登记量</h3>
      <Facts values={[
        ['资料 / 不可变版本', `${status.storage.registered_assets_count} / ${status.storage.registered_versions_count}`],
        ['全部版本逻辑字节数', size(status.storage.registered_version_bytes)],
        ['未清理原件对象键数', status.storage.retained_unique_blob_count],
        ['未清理原件登记量（按键去重）', size(status.storage.retained_unique_blob_bytes)],
        ['过去 24 小时新增版本', status.storage.versions_created_24h_count],
        ['过去 24 小时新增逻辑字节数', size(status.storage.version_bytes_created_24h)],
        ['对象存储实际占用', '未上报'],
      ]} />
      <p className="hint">以上来自数据库版本记录，包含保留的历史记录，不等于存储服务实际占用或账单；未包含分段上传、派生文件和存储副本。</p>
      <h3 className="form-section-title">尚未取得的观测</h3>
      <Facts values={[
        ['本地磁盘压力判定', '未上报（已有报告可查看可用字节数）'], ['来源采集延迟', '未上报'],
        ['Vibe42 Credits 用量', '未上报'], ['CLI 版本矩阵核验结果', '未上报'],
      ]} />
    </>}</QueryState>
  </section>;
}

function Facts({ values }: { values: [string, ReactNode][] }) {
  return <dl className="dl">{values.map(([label, value]) => <div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}</dl>;
}
function seconds(value: number | null, missing = '未上报') { return value == null ? missing : `${value.toLocaleString('zh-CN', { maximumFractionDigits: 1 })} 秒`; }
function milliseconds(value: number | null) { return seconds(value == null ? null : value / 1000); }
function reportExpires(receivedAt: string, freshnessSeconds: number) { return date(new Date(new Date(receivedAt).getTime() + freshnessSeconds * 1000).toISOString()); }
function tokens(value: OperationsStatus['model_usage']['total']) {
  return value.tokens == null ? '未报告' : `${value.tokens.toLocaleString()}（${value.reported_invocations} 次调用有此数据）`;
}
function DeviceObservations({ devices }: { devices: OperationsStatus['devices'] }) {
  const recordingLabels = { prepared: '等待开始', recording: '正在录制', paused: '已暂停', stopped: '已停止', interrupted: '已中断' };
  return <section className="stack"><h3 className="form-section-title">设备与最新观测</h3>
    <Facts values={[
      ['已登记 / 有效凭据', `${devices.registered_count} / ${devices.valid_credentials_count}`],
      ['已撤销 / 已过期凭据', `${devices.revoked_count} / ${devices.expired_count}`],
      ['近期在线', devices.online_count], ['当前 / 过期 / 未上报', `${devices.current_report_count} / ${devices.stale_report_count} / ${devices.unreported_count}`],
    ]} />
    <p className="hint">仅有效设备凭据在最近 120 秒内收到报告才计为在线；Agent 是否运行另列，不能由录制状态推断。</p>
    {!devices.items.length && <Empty title="尚无登记设备" />}
    {devices.items.map(device => <details className="expand" key={device.id}>
      <summary>{device.name} · {({ online: '近期在线', offline: '离线或凭据失效', unreported: '在线状态未上报' })[device.online_status]} · {({ current: '当前报告', stale: '过期报告', unreported: '未上报' })[device.report_status]}</summary>
      <div className="stack"><Facts values={[
        ['设备编号', <code>{device.id}</code>], ['凭据状态', ({ valid: '有效', revoked: '已撤销', expired: '已过期', identity_inactive: '账号已停用' })[device.credential_state]],
        ['凭据有效期', date(device.expires_at)],
      ]} />{device.observation ? <>
        {device.report_status === 'stale' && <p className="alert alert-warn">以下是上次接收到的报告，不能代表当前状态。</p>}
        <Facts values={[
          ['服务端收到报告', date(device.observation.received_at)], ['报告时效截止', reportExpires(device.observation.received_at, 120)],
          ['Agent', device.observation.agent_running ? '报告为运行中' : '报告为未运行'],
          ['待处理操作', device.observation.pending_operations], ['最早待处理操作', date(device.observation.oldest_pending_at)],
          ['持久冲突记录（含历史保全）', device.observation.sync_conflict_count ?? '未上报'],
          ['磁盘可用空间', device.observation.disk_available_bytes == null ? '未上报' : size(device.observation.disk_available_bytes)],
          ['录制状态', recordingLabels[device.observation.recording_state]],
          ['已封存可上传片段时长', milliseconds(device.observation.pending_recording_duration_ms)],
        ]} />
        <div className="table-scroll"><table className="table"><thead><tr><th>轨道</th><th>RMS</th><th>距最近采样</th><th>距最近写入</th><th>是否停滞</th></tr></thead><tbody>
          {device.observation.recording_tracks.map((track, index) => <tr key={`${track.kind}-${index}`}>
            <td>{({ screen: '屏幕', system_audio: '系统音', microphone: '麦克风', camera: '摄像头' })[track.kind]}</td>
            <td>{track.rms == null ? '未测量' : track.rms.toFixed(3)}</td><td>{seconds(track.seconds_since_sample, '未测量')}</td>
            <td>{seconds(track.seconds_since_write, '未测量')}</td><td>{track.stalled ? '报告停滞' : '未报告停滞'}</td>
          </tr>)}
        </tbody></table></div>
        {!device.observation.recording_tracks.length && <p className="hint">这次报告没有轨道观测。</p>}
      </> : <p className="hint">设备尚未上报运行、磁盘或采集状态。</p>}</div>
    </details>)}
    {devices.has_more && <p className="hint">此处显示最近登记的 100 台设备；统计覆盖全部设备。</p>}
  </section>;
}
