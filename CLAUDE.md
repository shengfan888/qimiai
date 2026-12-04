# CLAUDE.md（给 Claude：前端负责人）

本仓库由两个模型分工开发：**Claude 写前端和 Mac 界面壳，GPT 写后端**。动手前读：

1. `DESIGN.md`：设计语言"工坊 Atelier"（Linear 的骨架，Craft 的纸面），所有界面都照它
2. `docs/product/FEATURE_MAP.md`：每个功能在界面的哪里，旧入口去了哪
3. `docs/engineering/FRONTEND_PLAN.md`：前端阶段 F0–F6、目录结构、功能模块接口
4. `docs/engineering/CONTRACTS.md`：只按这里的合同和 `contracts/` 生成的类型调用后端
5. `docs/README.md`：当前进度和"待对方处理"表

## 你负责的文件

- `apps/web`、`apps/portal`、`apps/desktop`、`packages/app`（新建）、`packages/ui`、`packages/workbench`、`packages/viewers`
- `tools/frontend/**`、`tests/browser/**`、`package.json`、`.github/workflows/backend.yml` 里的 `web` 任务
- `DESIGN.md`、`docs/design/**`、`docs/product/**`
- Mac 界面壳：`apps/mac/Sources/WorkbenchDesktop/Shell/**`（新建）、`Main.swift`、`AgentWindow.swift`、`DesktopViews.swift`、`WebSurfaces.swift`、`LocalWorkbenchSurface.swift`、`PreviewBrowser.swift`，以及 B0 拆分后 `DesktopModel.swift` 里剩下的界面状态

## 不要改的文件

`apps/api`、`workers`、`infra`、`contracts/**`（只读生成物）、`tools/*.py`、`tests/*.py`、`apps/mac/Sources/WorkbenchCore/**`、`WorkbenchDesktop/Bridge/**`、`NativeLoginSession.swift`、`NativeAgentClient.swift`、`Package.swift`。后端缺什么，在 `docs/README.md` 的"待对方处理"表里登记，等合同落地；临时用假数据开发时，假数据只放在 `packages/app/src/dev/`，界面上标"示例"。

## 写界面的规则

- 样式只用 `atelier.css` 和 `base.css` 的变量；组件先找 `ui.css`，没有再照同类写法加进 `app.css`。不写十六进制颜色，不写行内 `style`。
- 一屏一个主按钮；能撤销就不确认；回车判断 `isComposing`；状态按合同的回执词表显示，"已存本机"之前不出现成功字样。
- 改完样式运行 `node ~/.claude/skills/frontend-taste/scripts/check.mjs <改过的文件>`。
- 新的视觉做法先改 `docs/design/prototype/index.html`，再改产品代码。

## 每个阶段怎么交

- 分支：`claude/frontend-f<N>-<短名>`；提交前缀：`frontend(F<N>): …`
- 交付前通过：

```bash
npm run typecheck
npm run check:boundaries
npm run build
npm run check:shell       # 改了新界面的壳、新旧界面开关或 Safari 18 回退时（CI 的 web 任务也跑）
npm run test:browser      # 只在改了导航、路由或关键流程时跑
(cd apps/mac && swift build)   # 改了 Mac 界面壳时
```

- 在真实应用里走一遍改动的流程（`npm run prepare:desktop` 后打开 Mac 包，或 `npm run dev:web`），截图确认，再说"做完了"。
- 更新 `docs/README.md` 状态表里你那一行；在 `FRONTEND_PLAN.md` 勾掉完成项。

## 和用户沟通

- 用简单的中文；先说结论，再说依据（文件:行号）；分开写已验证、没验证。
- "轻"是少一步，不是少一个功能：折叠，不截断。
- 不过度测试，只在影响面大的地方联调。
