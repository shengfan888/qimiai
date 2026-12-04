import { useRef, useState } from 'react';
import { ArrowUp, House } from 'lucide-react';
import { Empty, useAutosize } from '../../../../ui/src';
import { defineFeature } from '../../registry';
import { BackToLegacy } from '../../shared/BackToLegacy';
import { Page } from '../../shared/Page';

/** 我的工作。F0 只有骨架：输入框能打字、会按内容长高；开始会话在 F2 接上，"等我处理""继续"在 F1、F2 接数据。 */
function HomeView() {
  const [draft, setDraft] = useState('');
  const input = useRef<HTMLTextAreaElement>(null);
  useAutosize(input, draft);
  return (
    <Page title="我的工作">
      <div>
        <div className="composer">
          <textarea
            ref={input}
            rows={1}
            value={draft}
            onChange={(event) => setDraft(event.target.value)}
            aria-label="开始一个 Agent 会话"
            placeholder="开始一个 Agent 会话"
          />
          <div className="composer-bar">
            <span className="grow" />
            <button className="btn btn-primary btn-icon btn-send" type="button" aria-label="开始会话（还没接上）" disabled>
              <ArrowUp className="i" />
            </button>
          </div>
        </div>
        <p className="composer-hint">新界面还在搭建：这里先只能打字，开始会话在 F2 接上。现在请在旧界面里开始会话。</p>
      </div>
      <Empty
        title="新界面在搭建中"
        detail="现在只有窗口骨架。等我处理、继续、最近的资料会在后面几步接上真实数据。"
        action={<BackToLegacy />}
      />
    </Page>
  );
}

export const home = defineFeature({
  id: 'home',
  nav: { label: '我的工作', icon: House, path: '/', order: 10 },
  routes: [{ path: '/', view: HomeView }],
});
