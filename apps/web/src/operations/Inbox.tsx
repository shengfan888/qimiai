import { useState } from 'react';
import { FilePenLine, Plus } from 'lucide-react';
import { object, rows, text, type Row, type Success } from '../../../../packages/workbench/src/api';
import { navigate, useCollection, useResource, useRoute, useRuntime } from '../../../../packages/workbench/src/runtime';
import { Attachments, FixedFiles } from '../../../../packages/workbench/src/files';
import { Collection, Dialog, Empty, ErrorNotice, Form, Header, Loading, Markdown, MutationButton, QueryState, Status, Table, date } from '../../../../packages/workbench/src/ui';
import { ProjectLink, ProjectPicker, StateText } from './shared';
import { QuickAssign, useQuickCapture } from '../QuickCapture';

type InboxItem = Success<'/v1/inbox/{item_id}'>;
type SourceKind = 'manual_upload' | 'manual_chat' | 'capture' | 'external_import';

export function Inbox() {
  const quick = useQuickCapture();
  const url = useRoute();
  const [creating, setCreating] = useState(false);
  const selected = url.pathname.split('/')[2];
  const setSelected = (id?: string) => navigate(id ? `/inbox/${id}` : '/inbox');
  return <>
    <Header title="资料" description="录音、录屏、导入和随手写的资料都先放在这里。稍后归项目，原件仍仅自己可见。"
      actions={<><button className="btn" onClick={() => quick.open('note')}><FilePenLine className="i" />继续写</button><button className="btn btn-ghost" onClick={() => setCreating(true)}>登记其他来源</button></>} />
    <Collection path="/v1/inbox?order=recent" columns={[
      { label: '原料', render: row => <div><strong className="cell-main">{text(row, 'title')}</strong><p className="cell-sub">{text(row, 'source_reference')}</p></div> },
      { label: '来源', render: row => <StateText value={row.source_kind} /> },
      { label: '完整性', render: row => <StateText value={row.completeness} /> },
      { label: '整理状态', render: row => <StateText value={row.state} /> },
      { label: '项目', render: row => Array.isArray(row.project_ids) && row.project_ids.length ? <span>{row.project_ids.length} 个项目</span> : <span className="text-3">稍后整理</span> },
      { label: '收集时间', render: row => date(row.created_at) },
    ]} onOpen={row => setSelected(row.id)} />
    {creating && <Dialog title="收集私有原料" onClose={() => setCreating(false)}>
      <NewInbox onClose={() => setCreating(false)} onCreated={id => { setCreating(false); setSelected(id); }} />
    </Dialog>}
    {selected && <Dialog title="原料与项目归属" wide onClose={() => setSelected(undefined)}><InboxDetail id={selected} /></Dialog>}
  </>;
}

function NewInbox({ onClose, onCreated }: { onClose: () => void; onCreated: (id: string) => void }) {
  const { api } = useRuntime();
  const [source, setSource] = useState<SourceKind>('manual_upload');
  const [files, setFiles] = useState<Row[]>([]);
  const [capture, setCapture] = useState<Row>();
  const [choosingCapture, setChoosingCapture] = useState(false);
  return <div className="stack">
    <div className="field"><label className="label" htmlFor="inbox-source-kind">原料来源</label>
      <select className="select" id="inbox-source-kind" value={source} onChange={e => { setSource(e.target.value as SourceKind); setCapture(undefined); }}>
        <option value="manual_upload">手动上传</option><option value="manual_chat">手动摘录</option>
        <option value="external_import">外部导入</option><option value="capture">已有采集记录</option>
      </select>
    </div>
    {source === 'capture' && <div className="stack">
      <div className="row"><span>{capture ? text(capture, 'label') : '还没有选择采集记录'}</span><button className="btn" type="button" onClick={() => setChoosingCapture(true)}>选择采集记录</button></div>
      {choosingCapture && <CapturePicker onSelect={row => { setCapture(row); setChoosingCapture(false); }} />}
    </div>}
    <Attachments value={files} onChange={setFiles} allowExisting={false} />
    <p className="hint">每条原料可关联一个私有附件。需要保留多份原件时，请分别收集。</p>
    <Form key={source} label="保留原料" onCancel={onClose} fields={[
      { name: 'title', label: '原料名称', required: true, maxLength: 255 },
      { name: 'source_reference', label: '来源说明', maxLength: 2048, hint: '例如文件出处、会话名称或原始链接。' },
      { name: 'source_time', label: '原始时间', type: 'datetime-local' },
      { name: 'completeness', label: '内容完整性', type: 'select', required: true, initial: 'unknown', options: [
        { value: 'complete', label: '完整' }, { value: 'partial', label: '部分内容' }, { value: 'unknown', label: '尚未核实' },
      ] },
      { name: 'note', label: source === 'manual_chat' ? '摘录内容' : '整理备注', type: 'textarea', maxLength: 20000 },
    ]} onSave={async values => {
      if (files.length > 1) throw new Error('一条原料只能关联一个附件，请先移除多余关联。');
      if (source === 'capture' && !capture) throw new Error('请选择一条实际采集记录。');
      const result = await api.write<Success<'/v1/inbox', 'post'>>('/v1/inbox', {
        title: values.title, source_kind: source, source_reference: values.source_reference || null,
        source_time: values.source_time || null, completeness: values.completeness,
        asset_version_id: files[0]?.id || null, capture_session_id: source === 'capture' ? capture!.id : null,
        metadata: values.note ? { note: values.note } : {},
      });
      onCreated(result.id);
    }} />
  </div>;
}

function InboxDetail({ id }: { id: string }) {
  const q = useResource<InboxItem>(`/v1/inbox/${id}`);
  return <QueryState query={q}>{item => <InboxContent key={item.id} item={item} />}</QueryState>;
}

function InboxContent({ item }: { item: InboxItem }) {
  const { api } = useRuntime();
  const quick = useQuickCapture();
  const [editing, setEditing] = useState<Row | 'new'>();
  const [project, setProject] = useState<Row>();
  const start = (candidate?: Row) => {
    setEditing(candidate || 'new');
    setProject(candidate ? { id: text(candidate, 'project_id'), name: '当前候选项目' } : undefined);
  };
  const candidates = rows(item.candidates);
  return <div className="stack">
    <div className="row"><h2 className="form-section-title grow">{item.title}</h2><Status value="private" /><StateText value={item.state} /><button className="btn" onClick={() => quick.edit(item)}><FilePenLine className="i" />编辑资料</button></div>
    <dl className="dl"><div><dt>来源</dt><dd><StateText value={item.source_kind} /> {item.source_reference || '未补充出处'}</dd></div>
      <div><dt>原始时间</dt><dd>{date(item.source_time)}</dd></div><div><dt>完整性</dt><dd><StateText value={item.completeness} /></dd></div></dl>
    {text(object(item.metadata), 'note') && <Markdown>{text(object(item.metadata), 'note')}</Markdown>}
    {item.asset_version_id && <FixedFiles ids={[item.asset_version_id]} />}
    {item.capture_session_id && <CaptureSource id={item.capture_session_id} />}
    <QuickAssign item={item} />
    <details className="expand"><summary>高级归属判断 · 跨项目与排除</summary><div className="stack">
    <div className="row"><h3 className="form-section-title">归属判断</h3><span className="grow" /><button className="btn" onClick={() => start()}><Plus className="i" />新增判断</button></div>
    {candidates.length ? <Table items={candidates} columns={[
      { label: '项目', render: row => <ProjectLink id={text(row, 'project_id')} /> },
      { label: '判断', render: row => <Status value={row.classification} /> },
      { label: '依据', render: row => text(row, 'reason', '未填写') },
      { label: '操作', render: row => <div className="row">
        <button className="btn btn-ghost btn-sm" onClick={() => start(row)}>修改判断</button>
        {row.confirmed ? <Status value="confirmed" /> : row.classification === 'uncertain' ? <span className="text-3">明确判断后可确认</span> :
          <MutationButton label={row.classification === 'excluded' ? '确认排除' : '确认归属'} path={`/v1/inbox/${item.id}/candidates/${row.id}/confirm`} options={{ revision: item.revision }} />}
      </div> },
    ]} /> : <Empty title="还没有归属判断" detail="选择可访问的项目，记录关联依据后再确认。" />}
    {editing && <section className="stack">
      <h3 className="form-section-title">{editing === 'new' ? '新增归属判断' : '修改归属判断'}</h3>
      <ProjectPicker value={project} onChange={setProject} />
      {project && <ProjectLink id={project.id} />}
      <Form key={editing === 'new' ? 'new' : editing.id} label="保存判断" onCancel={() => setEditing(undefined)} fields={[
        { name: 'classification', label: '关联判断', type: 'select', required: true, initial: editing === 'new' ? 'uncertain' : editing.classification, options: [
          { value: 'relevant', label: '相关' }, { value: 'cross_project', label: '跨项目相关' },
          { value: 'uncertain', label: '尚待判断' }, { value: 'excluded', label: '排除关联' },
        ] },
        { name: 'reason', label: '判断依据', type: 'textarea', maxLength: 2000, initial: editing === 'new' ? '' : editing.reason },
      ]} onSave={async values => {
        if (!project) throw new Error('请先选择一个可访问的项目。');
        await api.write(`/v1/inbox/${item.id}/candidates`, { ...values, project_id: project.id }, { revision: item.revision });
        setEditing(undefined);
      }} />
    </section>}
    </div></details>
  </div>;
}

function CaptureSource({ id }: { id: string }) {
  const q = useResource<Row>(`/v1/capture/sessions/${id}`);
  return <QueryState query={q}>{source => <div className="list"><div className="list-row"><div className="grow"><strong>{text(source, 'label')}</strong><p className="list-desc">采集起始：{date(source.utc_origin)}</p></div><Status value={source.state} /></div></div>}</QueryState>;
}

function CapturePicker({ onSelect }: { onSelect: (row: Row) => void }) {
  const q = useCollection<Row>('/v1/capture/sessions');
  const [filter, setFilter] = useState('');
  const sessions = q.data?.pages.flatMap(page => page.items) || [];
  return <div className="stack"><label className="input"><input aria-label="筛选已加载的采集记录" placeholder="按采集名称筛选" value={filter} onChange={e => setFilter(e.target.value)} /></label>
    {q.isPending ? <Loading /> : q.error ? <ErrorNotice error={q.error} retry={() => void q.refetch()} /> : <Table items={sessions.filter(row => text(row, 'label').toLocaleLowerCase().includes(filter.toLocaleLowerCase()))} columns={[
      { label: '采集记录', render: row => text(row, 'label') }, { label: '起始时间', render: row => date(row.utc_origin) },
      { label: '操作', render: row => <button className="btn btn-sm" type="button" onClick={() => onSelect(row)}>选择记录</button> },
    ]} />}
    {q.hasNextPage && <button className="btn" type="button" disabled={q.isFetchingNextPage} onClick={() => void q.fetchNextPage()}>{q.isFetchingNextPage ? '加载中…' : '加载更多记录'}</button>}
  </div>;
}
