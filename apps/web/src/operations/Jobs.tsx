import { useState } from 'react';
import { RefreshCw } from 'lucide-react';
import { text, type Success } from '../../../../packages/workbench/src/api';
import { useResource } from '../../../../packages/workbench/src/runtime';
import { Empty, Header, MutationButton, QueryState, Status, Table } from '../../../../packages/workbench/src/ui';

type JobsResponse = Success<'/v1/jobs'>;
const jobNames: Record<string, string> = {
  'ingestion.parse': '原件解析', 'ingestion.model': '模型处理', 'search.reindex': '索引构建',
  'plugin.requirements': '需求提取', 'assets.verify': '文件校验', 'assets.cleanup': '原件清理',
  'assets.cleanup_upload': '上传清理',
};

export function Jobs() {
  const q = useResource<JobsResponse>('/v1/jobs');
  const [state, setState] = useState('');
  return <>
    <Header title="处理作业" description="显示当前账号最近 100 项作业。处理完成后，业务结果仍按各自流程审阅和确认。"
      actions={<button className="btn" disabled={q.isFetching} onClick={() => void q.refetch()}><RefreshCw className="i" />{q.isFetching ? '正在刷新…' : '刷新状态'}</button>} />
    <div className="field"><label className="label" htmlFor="job-state-filter">作业状态</label><select className="select" id="job-state-filter" value={state} onChange={e => setState(e.target.value)}>
      <option value="">全部状态</option><option value="queued">排队中</option><option value="leased">处理中</option>
      <option value="succeeded">已完成</option><option value="dead">需处理</option><option value="cancelled">已取消</option>
    </select></div>
    <QueryState query={q}>{page => {
      const items = page.items.filter(item => !state || item.state === state);
      return items.length ? <Table items={items} columns={[
        { label: '作业', render: row => <div><strong>{jobNames[text(row, 'kind')] || text(row, 'kind')}</strong><p className="cell-sub mono">{row.id}</p></div> },
        { label: '状态', render: row => <Status value={row.state} /> },
        { label: '尝试次数', numeric: true, render: row => String(row.attempts) },
        { label: '处理信息', render: row => text(row, 'error_code', '—') },
        { label: '操作', render: row => ['queued', 'leased'].includes(text(row, 'state')) ?
          <MutationButton label="取消作业" path={`/v1/jobs/${row.id}/cancel`} options={{ revision: row.revision }}
            confirm="取消后，这次作业不再接收新的处理结果。已经发生的外部调用不会因此撤回。" /> : '—' },
      ]} /> : <Empty title={state ? '没有符合条件的作业' : '还没有处理作业'} detail="上传、解析和索引构建产生的作业会显示在这里。" />;
    }}</QueryState>
  </>;
}
