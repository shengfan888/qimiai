import { useState } from 'react';
import { Copy, Search, X } from 'lucide-react';
import { type Row, text } from '../../../packages/workbench/src/api';
import { route, useCollection, useResource, useRoute } from '../../../packages/workbench/src/runtime';
import { Empty, ErrorNotice, Header, Loading, Markdown, Status, date } from '../../../packages/workbench/src/ui';
import { frameworkFor } from './agent-config';
import './AgentWorkspace.css';

type CloudSession = Row & { title: string; agent: string; project_id?: string; workspace_label: string; state: string; archived: boolean; role_name?: string; model?: string; effort?: string; message_count: number; local_updated_at: string };
type CloudDetail = CloudSession & { messages: { id: string; role: string; text: string; created_at?: string }[] };
export function CloudAgentHistory() {
  const url = useRoute(), selected = url.searchParams.get('conversation');
  const sessions = useCollection<CloudSession>('/v1/agent-sessions?include_archived=true&limit=50'), projects = useCollection('/v1/projects');
  const detail = useResource<CloudDetail>(selected ? `/v1/agent-sessions/${encodeURIComponent(selected)}` : undefined);
  const [query, setQuery] = useState(''), [showArchived, setShowArchived] = useState(false), [copied, setCopied] = useState(''), [copyError, setCopyError] = useState<unknown>();
  const names = new Map(projects.data?.pages.flatMap(page => page.items).map(item => [item.id, text(item, 'name')]) || []);
  const groups = new Map<string, CloudSession[]>();
  for (const session of sessions.data?.pages.flatMap(page => page.items) || []) {
    if (session.archived !== showArchived || !`${session.title} ${session.agent} ${session.workspace_label}`.toLowerCase().includes(query.toLowerCase())) continue;
    const key = session.project_id || ''; groups.set(key, [...(groups.get(key) || []), session]);
  }
  return <><Header title="Agent 历史" description="查看当前账号已同步的完整对话。继续执行请回到原设备上的会话。" /><ErrorNotice error={sessions.error || projects.error} retry={() => void sessions.refetch()} />
    <div className="agent-layout"><aside className="agent-directory" aria-label="云端 Agent 历史"><label className="field"><span className="label">查找会话</span><div className="agent-search"><Search className="i" /><input className="input" type="search" value={query} onChange={event => setQuery(event.target.value)} placeholder="标题、工具或工作区" /></div></label><button className="btn btn-ghost" onClick={() => setShowArchived(!showArchived)}>{showArchived ? '返回未归档会话' : '查看归档'}</button>
      {sessions.isPending ? <Loading /> : !groups.size ? <p className="hint">{query ? '没有匹配的已加载会话。' : '尚无已同步对话。本机历史仍由原设备保留。'}</p> : Array.from(groups).map(([id, items]) => <details open key={id || 'unassigned'}><summary className="agent-group-title">{names.get(id) || (id ? '关联项目' : '未归项目')} · {items.length}</summary>{items.map(item => <a className={`agent-session ${selected === item.id ? 'is-active' : ''}`} href={route(`/agents?conversation=${item.id}`)} key={item.id}><strong>{item.title}</strong><small>{frameworkFor(item.agent === 'pi' ? 'piagent' : item.agent)?.name || item.agent} · {item.message_count} 条消息</small><Status value={item.state} /></a>)}</details>)}
      {sessions.hasNextPage && <button className="btn" disabled={sessions.isFetchingNextPage} onClick={() => void sessions.fetchNextPage()}>加载更多会话</button>}
    </aside><section className="agent-conversation" aria-label="已同步对话">{!selected ? <Empty title="选择一个历史会话" detail="可查看消息、工具记录与错误提示。本页只读，不会重新执行任务。" /> : detail.isPending ? <Loading /> : detail.error ? <ErrorNotice error={detail.error} retry={() => void detail.refetch()} /> : detail.data && <><div className="agent-toolbar"><div className="grow"><strong>{detail.data.title}</strong><p className="hint">{detail.data.workspace_label} · 同步记录更新于 {date(detail.data.local_updated_at)}</p></div><a className="btn btn-ghost btn-icon" aria-label="收起历史" href={route('/agents')}><X className="i" /></a></div><div className="agent-chat-body"><nav className="agent-nodes" aria-label="消息快速定位">{detail.data.messages.filter(message => message.role === 'user').map((message, index) => <button className="btn btn-ghost" key={message.id} aria-label={`定位第 ${index + 1} 条消息`} onClick={() => document.getElementById(`cloud-${message.id}`)?.scrollIntoView({ block: 'start' })}>{index + 1}</button>)}</nav><div className="agent-messages"><ErrorNotice error={copyError} />{detail.data.messages.length ? detail.data.messages.map(message => <article id={`cloud-${message.id}`} key={message.id} className={`agent-message role-${message.role}`}><div className="row"><small>{({ user: '你', assistant: 'Agent', tool: '工具记录', error: '执行提示', system: '会话记录' }[message.role] || message.role)}{message.created_at ? ` · ${date(message.created_at)}` : ''}</small><span className="grow" /><button className="btn btn-ghost btn-sm" onClick={async () => { try { await navigator.clipboard.writeText(message.text); setCopied(message.id); setCopyError(undefined); } catch (error) { setCopyError(error); } }}><Copy className="i" />{copied === message.id ? '已复制' : '复制'}</button></div>{message.role === 'tool' ? <details><summary>{message.text.split('\n')[0].slice(0, 120)}</summary><pre>{message.text}</pre></details> : <Markdown>{message.text}</Markdown>}</article>) : <Empty title="此会话还没有消息" detail="原设备产生并同步消息后，会显示在这里。" />}</div></div></>}
    </section></div></>;
}
