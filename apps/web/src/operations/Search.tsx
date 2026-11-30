import { useState } from 'react';
import { ExternalLink, Plus } from 'lucide-react';
import { object, query, text, type Row, type Success } from '../../../../packages/workbench/src/api';
import { route, useResource, useRuntime } from '../../../../packages/workbench/src/runtime';
import { Collection, Dialog, Empty, Form, Header, QueryState, MutationButton, Status, Table, type Field } from '../../../../packages/workbench/src/ui';
import { EvidenceViewer } from '../../../../packages/viewers/src';
import { ProjectPicker, StateText, type ProjectDetail } from './shared';

type SemanticResponse = Success<'/v1/search/semantic', 'post'>;
type Policy = Success<'/v1/projects/{project_id}/ai-policy'>;

export function Search() {
  const { api } = useRuntime();
  const [project, setProject] = useState<Row>();
  const [mode, setMode] = useState<'text' | 'semantic'>('text');
  const [searchPath, setSearchPath] = useState<string>();
  const [semantic, setSemantic] = useState<SemanticResponse>();
  const [selected, setSelected] = useState<Row>();
  const policy = useResource<Policy>(mode === 'semantic' && project ? `/v1/projects/${project.id}/ai-policy` : undefined);
  const changeProject = (value: Row | undefined) => { setProject(value); setSearchPath(undefined); setSemantic(undefined); };
  const fields: Field[] = [
    { name: 'q', label: mode === 'text' ? '关键词' : '想查找的内容', required: true, maxLength: mode === 'text' ? 200 : 1000 },
    ...(mode === 'semantic' ? [
      { name: 'provider', label: '项目获准的模型服务', type: 'select' as const, required: true,
        options: (policy.data?.allowed_providers || []).map(provider => ({ value: provider, label: provider })) },
      { name: 'model', label: '向量模型', required: true, maxLength: 200, hint: '与当前搜索索引的模型一致。' },
    ] : []),
  ];
  const columns = [
    { label: '原件与命中内容', render: (row: Row) => <div><strong className="cell-main">{text(row, 'filename')}</strong><p className="cell-sub">{text(row, 'snippet')}</p></div> },
    { label: '位置', render: (row: Row) => locationLabel(object(row.location)) },
    { label: '固定版本', render: (row: Row) => <span className="mono text-3">{text(row, 'version_id').slice(-8)}</span> },
    { label: mode === 'text' ? '相关度' : '向量距离', numeric: true, render: (row: Row) => {
      const value = mode === 'text' ? row.score : row.distance;
      return typeof value === 'number' ? value.toFixed(3) : '—';
    } },
  ];
  return <>
    <Header title="检索" description="在当前获准的原件中查找内容，打开命中位置核对证据。" />
    <div className="tabs" role="tablist" aria-label="检索方式">
      {([['text', '全文检索'], ['semantic', '语义检索']] as const).map(([value, label]) => <button className="tab" role="tab" aria-selected={mode === value} key={value} onClick={() => { setMode(value); setSearchPath(undefined); setSemantic(undefined); }}>{label}</button>)}
    </div>
    <section className="stack">
      <ProjectPicker value={project} onChange={changeProject} optional={mode === 'text'} />
      {mode === 'semantic' && !project ? <Empty title="先选择项目" detail="语义检索使用该项目获准的模型服务和当前索引。" /> :
        mode === 'semantic' ? <QueryState query={policy}>{value => value.allowed_providers.length ?
          <Form key={`semantic:${project?.id}`} fields={fields} label="运行语义检索"
            description="这次操作会调用所选模型计算查询向量；模型权限与额度由项目策略限定。"
            onSave={async values => {
              if (!String(values.q).trim()) throw new Error('请填写想查找的内容。');
              setSemantic(undefined);
              const result = await api.write<SemanticResponse>('/v1/search/semantic', {
                project_id: project!.id, query: values.q, provider: values.provider, model: values.model, limit: 20,
              });
              setSemantic(result);
            }} /> : <Empty title="项目尚未允许模型服务" detail="请联系项目负责人配置 AI 策略后再运行语义检索。" />}</QueryState> :
          <Form key={`text:${project?.id || 'all'}`} fields={fields} label="查找内容" onSave={async values => {
            if (!String(values.q).trim()) throw new Error('请填写检索关键词。');
            setSearchPath(query('/v1/search', { q: String(values.q).trim(), project_id: project?.id, limit: 20 }));
          }} />}
    </section>
    {searchPath && <section className="stack"><h2 className="form-section-title">全文检索结果</h2><Collection key={searchPath} path={searchPath} columns={columns} onOpen={setSelected} /></section>}
    {semantic && <section className="stack"><h2 className="form-section-title">语义检索结果</h2><p className="hint">距离较小表示模型计算的内容更接近，请以原件为准。</p>
      {semantic.items.length ? <Table items={semantic.items} columns={columns} onOpen={setSelected} /> : <Empty title="没有匹配的向量结果" detail="检查当前索引是否包含所选模型与获准原件的向量。" />}</section>}
    {project && <IndexManager key={project.id} projectID={project.id} />}
    {selected && <Dialog title={text(selected, 'filename', '固定版本证据')} wide onClose={() => setSelected(undefined)}>
      <EvidenceViewer versionID={text(selected, 'version_id')} filename={text(selected, 'filename') || undefined}
        anchor={object(selected.location)} onClose={() => setSelected(undefined)} />
    </Dialog>}
  </>;
}

function IndexManager({ projectID }: { projectID: string }) {
  const { api, actor } = useRuntime();
  const project = useResource<ProjectDetail>(`/v1/projects/${projectID}`);
  const [building, setBuilding] = useState(false);
  const [queued, setQueued] = useState<Success<'/v1/projects/{project_id}/search/reindex', 'post'>>();
  return <QueryState query={project}>{value => {
    const canEdit = actor.is_admin || value.my_role === 'owner' || value.my_role === 'editor';
    return <section className="stack">
      <div className="row"><h2 className="form-section-title">搜索索引版本</h2><span className="grow" />{canEdit && <button className="btn" onClick={() => setBuilding(true)}><Plus className="i" />构建索引</button>}</div>
      <p className="text-2">新索引构建后再切换使用。等待向量的版本需要先补齐对应处理结果。</p>
      {queued && <div className="alert row" role="status"><span>索引构建</span><Status value={queued.state} /><a href={route('/jobs')}>查看作业状态</a></div>}
      <Collection path={`/v1/projects/${projectID}/search/indexes`} columns={[
        { label: '索引版本', render: row => <div><strong>{text(row, 'name')}</strong><p className="cell-sub">{text(row, 'tokenizer')}</p></div> },
        { label: '状态', render: row => <StateText value={row.state} /> },
        { label: '已索引原件', numeric: true, render: row => typeof row.versions_indexed === 'number' ? row.versions_indexed : '—' },
        { label: '操作', render: row => canEdit && ['ready', 'retired', 'awaiting_embeddings'].includes(text(row, 'state')) ?
          <MutationButton label={row.state === 'awaiting_embeddings' ? '核验并切换' : '切换到此版本'} path={`/v1/search/indexes/${row.id}/activate`}
            options={{ revision: row.revision }} confirm="检索将改用这个固定索引版本。已保存的原件与证据引用保持原版本。" /> : row.state === 'active' ? <span className="text-2">当前使用</span> : '—' },
      ]} />
      <a className="btn btn-ghost" href={route(`/projects/${projectID}/assets`)}>进入项目资料<ExternalLink className="i" /></a>
      {building && <Dialog title="构建搜索索引" onClose={() => setBuilding(false)}><Form label="开始构建" onCancel={() => setBuilding(false)} fields={[
        { name: 'index_version', label: '索引版本名称', required: true, maxLength: 100, hint: '使用字母、数字、点、短横线或下划线；新名称代表一次独立构建。' },
        { name: 'provider', label: '向量服务（可选）', maxLength: 100, hint: '需要向量索引时，同时填写服务、模型与维度。留空仅构建全文索引。' },
        { name: 'model', label: '向量模型（可选）', maxLength: 255 },
        { name: 'dimensions', label: '向量维度（可选）', type: 'number', min: 1, max: 8192 },
      ]} onSave={async values => {
        const name = String(values.index_version).trim();
        if (!/^[A-Za-z0-9_.-]{1,100}$/.test(name)) throw new Error('索引版本名称只能包含字母、数字、点、短横线或下划线。');
        const provider = String(values.provider || '').trim(), model = String(values.model || '').trim();
        const specified = !!(provider || model || values.dimensions !== '');
        if (specified && (!provider || !model || !Number.isInteger(values.dimensions) || Number(values.dimensions) < 1 || Number(values.dimensions) > 8192)) throw new Error('请同时填写向量服务、模型和 1–8192 之间的整数维度，或全部留空。');
        const job = await api.write<Success<'/v1/projects/{project_id}/search/reindex', 'post'>>(`/v1/projects/${projectID}/search/reindex`, {
          index_version: name, config: { tokenizer: 'jieba-0.42.1/simple', embeddings: specified ? [{ provider, model, dimensions: values.dimensions }] : [] },
        });
        setBuilding(false); setQueued(job);
      }} /></Dialog>}
    </section>;
  }}</QueryState>;
}

function locationLabel(location: Record<string, unknown>): string {
  if (typeof location.page === 'number') return `第 ${location.page} 页`;
  if (typeof location.sheet === 'string') return `${location.sheet}${typeof location.cell === 'string' ? ` · ${location.cell}` : ''}`;
  if (typeof location.start_ms === 'number') return `${(location.start_ms / 1000).toFixed(1)} 秒${typeof location.end_ms === 'number' ? `–${(location.end_ms / 1000).toFixed(1)} 秒` : ''}`;
  if (typeof location.slide === 'number') return `第 ${location.slide} 张幻灯片`;
  if (typeof location.paragraph === 'number') return `第 ${location.paragraph} 段`;
  if (typeof location.line === 'number') return `第 ${location.line} 行`;
  return '查看原件定位';
}
