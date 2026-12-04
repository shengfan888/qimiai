import { test, expect, type Page } from "@playwright/test";
import { readFile, writeFile } from "node:fs/promises";

const enabled = !!process.env.FDE_E2E_LOCAL;
test.describe("真实客户协作闭环", () => {
  test.skip(!enabled, "需本地隔离 UI 数据库与 prepare-browser 真实 OIDC 会话");
  test("提交 → 需求双确认 → 任务 → 固定交付验收 → 讨论", async ({
    browser,
  }) => {
    test.setTimeout(180000);
    const internal = await browser.newContext({
      storageState: ".local/browser/internal.json",
    });
    const customer = await browser.newContext({
      storageState: ".local/browser/portal.json",
    });
    const page = await internal.newPage(),
      portal = await customer.newPage();
    const errors: string[] = [];
    for (const p of [page, portal])
      p.on("pageerror", (e) => errors.push(e.message));
    const suffix = Date.now().toString().slice(-7),
      name = `协作验收 ${suffix}`;
    async function mutation(p: Page, path: string, click: () => Promise<void>) {
      const pending = p.waitForResponse(
        (r) =>
          new URL(r.url()).pathname === path &&
          ["POST", "PATCH", "PUT"].includes(r.request().method()),
      ).then(async (response) => ({ status: response.status(), body: await response.text() }));
      await click();
      const r = await pending;
      expect(r.status, `${path}: ${r.body}`).toBe(200);
      return JSON.parse(r.body);
    }
    async function dialogSave(p: Page, path: string, label: string) {
      return mutation(p, path, () =>
        p
          .getByRole("dialog")
          .last()
          .getByRole("button", { name: label, exact: true })
          .click(),
      );
    }
    async function confirm(p: Page, path: string, label: string) {
      await p.getByRole("button", { name: label, exact: true }).click();
      return dialogSave(p, path, label);
    }
    // 管理区要先重新验证密码（15 分钟有效）；本地开发域的测试账号与 prepare-browser.mjs 相同
    async function unlockAdmin(p: Page) {
      await p.goto("http://localhost:5173/#/admin");
      await p.getByRole("link", { name: "验证密码，打开管理" }).click();
      // 已登录时重新验证，Keycloak 只要密码、不显示用户名框：先等密码框出现，再看有没有用户名框
      const password = p.locator("#password"), username = p.locator("#username");
      await password.waitFor();
      if ((await username.isVisible()) && (await username.isEditable())) await username.fill("internal");
      await password.fill("fde-local-internal-only");
      await p.locator("#kc-login").click();
      await p.waitForURL("http://localhost:5173/#/management");
    }
    try {
      await unlockAdmin(page);
      await page.goto("http://localhost:5173/#/admin");
      await page
        .getByRole("button", { name: "新建客户组织", exact: true })
        .click();
      await page.getByLabel("组织名称").fill(name);
      const org = await dialogSave(page, "/v1/customer-orgs", "新建客户组织");
      // 内部工作区的项目列表只给"在云端管理新建项目"的链接；新建按钮在管理区
      await page.goto("http://localhost:5173/#/management/projects");
      await page.getByRole("button", { name: "新建项目", exact: true }).click();
      await page.getByLabel("客户组织").selectOption(org.id);
      await page.getByLabel("项目名称").fill(name);
      await page
        .getByLabel("项目说明")
        .fill("浏览器真实 API / 客户发布与固定版本验收。");
      const project = await dialogSave(page, "/v1/projects", "新建项目");
      const base = `http://localhost:5173/#/projects/${project.id}`,
        publicBase = `http://localhost:5174/#/projects/${project.id}`;
      await page.goto(`${base}/progress`);
      await page.getByRole("button", { name: "发布进度给客户" }).click();
      await page
        .getByLabel("客户可见进度")
        .fill("需求整理进行中，请补充材料并核对范围。");
      await dialogSave(
        page,
        `/v1/projects/${project.id}/publish-progress`,
        "发布给客户",
      );
      await page.goto(`${base}/settings`);
      await page.getByRole("button", { name: "邀请客户", exact: true }).click();
      await page.getByLabel("客户已验证邮箱").fill("customer@fde.test");
      await page.getByLabel("客户角色").selectOption("customer_confirmer");
      const invitation = await dialogSave(page, "/v1/invitations", "生成邀请");
      await page.getByRole("button", { name: "已记下，关闭" }).click();
      await portal.goto("http://localhost:5174/#/invitations");
      await portal.getByLabel("邀请码").fill(invitation.code);
      await mutation(portal, "/v1/portal/invitations/accept", () =>
        portal.getByRole("button", { name: "接受邀请", exact: true }).click(),
      );
      await portal.goto(`${publicBase}/submissions`);
      await portal
        .getByRole("button", { name: "提交需求或资料", exact: true })
        .click();
      await portal.getByLabel("标题").fill("客户原始需求");
      await portal
        .getByLabel("描述与补充说明")
        .fill("希望可以按固定版本审阅交付，讨论需要保留原始证据。");
      const submission = await dialogSave(
        portal,
        `/v1/portal/projects/${project.id}/submissions`,
        "确认提交",
      );
      await page.goto(`${base}/submissions/${submission.id}`);
      await expect(
        page.getByRole("heading", { name: "客户原始需求" }),
      ).toBeVisible();
      await page.getByRole("button", { name: "补充澄清", exact: true }).click();
      await page
        .getByLabel("澄清内容")
        .fill("已确认采用不可变文件版本，交付只发布固定清单。");
      await page.getByLabel("可见范围").selectOption("customer");
      await dialogSave(
        page,
        `/v1/submissions/${submission.id}/clarifications`,
        "保存澄清",
      );
      await portal.reload();
      await expect(
        portal.getByText("已确认采用不可变文件版本，交付只发布固定清单。"),
      ).toBeVisible();
      await page.goto(`${base}/requirements`);
      await page.getByRole("button", { name: "新建需求", exact: true }).click();
      await page.getByLabel("标题").fill("固定版本交付");
      await page
        .getByLabel("详细说明")
        .fill("交付清单冻结后不可修改，客户对清单指纹做一次验收。");
      await page.getByLabel("关联客户提交").selectOption(submission.id);
      const requirement = await dialogSave(
        page,
        `/v1/projects/${project.id}/requirements`,
        "保存需求草稿",
      );
      await mutation(page, `/v1/requirements/${requirement.id}/state`, () =>
        page.getByRole("button", { name: "提交团队确认" }).click(),
      );
      await confirm(
        page,
        `/v1/requirements/${requirement.id}/team-confirm`,
        "团队确认此版本",
      );
      await confirm(
        page,
        `/v1/requirements/${requirement.id}/publish`,
        "发布给客户确认",
      );
      await portal.goto(`${publicBase}/requirements/${requirement.id}`);
      await confirm(
        portal,
        `/v1/portal/requirements/${requirement.id}/confirm`,
        "确认此需求版本",
      );
      await expect(portal.getByText(/已确认于/)).toBeVisible();
      await page.goto(`${base}/tasks`);
      await page.getByRole("button", { name: "新增任务", exact: true }).click();
      await page.getByLabel("标题").fill("完成固定交付");
      await page.getByLabel("详细说明").fill("实现并检查固定清单验收。");
      await page.getByLabel("关联需求版本").selectOption(requirement.id);
      const task = await dialogSave(
        page,
        `/v1/projects/${project.id}/tasks`,
        "创建任务",
      );
      for (const state of ["in_progress", "in_review", "completed"]) {
        await page.getByRole("button", { name: "编辑任务" }).click();
        await page.getByLabel("任务状态").selectOption(state);
        await dialogSave(page, `/v1/tasks/${task.id}`, "保存任务");
      }
      await page.goto(`${base}/releases`);
      await page.getByRole("button", { name: "新建交付", exact: true }).click();
      await page.getByLabel("交付名称").fill("第一轮固定交付");
      await page.getByLabel("交付说明").fill("验收已确认需求对应的固定交付。");
      await page.getByLabel("包含的需求版本").selectOption(requirement.id);
      await page
        .getByRole("dialog")
        .getByRole("button", { name: "上传文件", exact: true })
        .click();
      const upload = page.locator("[data-upload-panel]");
      await upload
        .getByLabel("选择上传文件", { exact: true })
        .setInputFiles({
          name: `fixed-delivery-${suffix}.txt`,
          mimeType: "text/plain",
          buffer: Buffer.from("固定版本交付验收材料：需求与验收绑定清单。"),
        });
      await expect(
        upload.getByText("文件校验完成，尚未开始传输"),
      ).toBeVisible();
      const committed = page.waitForResponse(
        (r) =>
          /\/uploads\/[^/]+\/commit$/.test(new URL(r.url()).pathname) &&
          r.request().method() === "POST",
      );
      await upload.getByRole("button", { name: "开始上传" }).click();
      expect((await committed).status()).toBe(200);
      await expect(upload).not.toBeVisible();
      const release = await dialogSave(
        page,
        `/v1/projects/${project.id}/releases`,
        "保存交付草稿",
      );
      await confirm(page, `/v1/releases/${release.id}/freeze`, "冻结交付清单");
      await confirm(
        page,
        `/v1/releases/${release.id}/publish`,
        "发布交付给客户",
      );
      await portal.goto(`${publicBase}/releases/${release.id}`);
      await portal
        .getByRole("button", { name: "通过验收", exact: true })
        .click();
      await portal.getByLabel("验收备注").fill("确认此固定清单。");
      const accepted = await dialogSave(
        portal,
        `/v1/portal/releases/${release.id}/acceptance`,
        "确认通过验收",
      );
      expect(accepted.release.state).toBe("accepted");
      await page.goto(`${base}/conversations`);
      await page.getByRole("button", { name: "新建讨论", exact: true }).click();
      await page.getByLabel("讨论名称").fill("交付验收讨论");
      await page.getByLabel("类型").selectOption("customer_group");
      const memberOptions = await page
        .getByLabel("其他参与人")
        .locator("option")
        .evaluateAll((nodes) =>
          nodes.map((n) => ({
            value: (n as HTMLOptionElement).value,
            text: n.textContent || "",
          })),
        );
      const contact = memberOptions.find((v) => v.text.includes("客户"));
      expect(contact).toBeTruthy();
      await page.getByLabel("其他参与人").selectOption(contact!.value);
      const conversation = await dialogSave(
        page,
        `/v1/projects/${project.id}/conversations`,
        "建立讨论",
      );
      await page
        .getByLabel("消息内容")
        .fill("已完成本轮固定交付，欢迎继续补充反馈。");
      await mutation(
        page,
        `/v1/conversations/${conversation.id}/messages`,
        () =>
          page.getByRole("button", { name: "发送消息", exact: true }).click(),
      );
      await portal.goto(`${publicBase}/conversations/${conversation.id}`);
      // Creating the discussion changed its participants and the project's
      // authorization revision. goto above only changes the hash, retaining an
      // SSE stream with the earlier policy snapshot. Open a fresh document so
      // this straight-through workflow starts with the current authorization.
      // message-preflight/message-recovery separately verify interrupted sends.
      await portal.reload();
      await expect(
        portal.getByText("已完成本轮固定交付，欢迎继续补充反馈。"),
      ).toBeVisible();
      await portal.getByLabel("消息内容").fill("已收到，验收完成。");
      await mutation(
        portal,
        `/v1/portal/conversations/${conversation.id}/messages`,
        () =>
          portal.getByRole("button", { name: "发送消息", exact: true }).click(),
      );
      await page.reload();
      await expect(page.getByText("已收到，验收完成。")).toBeVisible();
      const denied = await portal.request.get(
        "http://localhost:5174/v1/projects",
      );
      expect([401, 403]).toContain(denied.status());
      await writeFile(
        ".local/browser/project.json",
        JSON.stringify({
          projectID: project.id,
          projectURL: `${base}/assets`,
          requirementID: requirement.id,
          taskID: task.id,
          releaseID: release.id,
          conversationID: conversation.id,
        }),
        { mode: 0o600 },
      );
      await page.screenshot({
        path: ".local/browser/internal-workflow.png",
        fullPage: true,
      });
      await portal.screenshot({
        path: ".local/browser/portal-workflow.png",
        fullPage: true,
      });
      expect(errors).toEqual([]);
    } finally {
      await internal.close();
      await customer.close();
    }
  });
});
