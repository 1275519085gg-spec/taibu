# Cloudflare Pages 部署指南

> 适用：把当前 Next.js 项目部署到 Cloudflare Pages，让中国大陆和全球用户都能快速访问。

## 为什么选 Cloudflare Pages 而不是 Vercel

| 对比 | Vercel | Cloudflare Pages |
|------|--------|------------------|
| 中国大陆访问 | ⚠️ 慢/不稳 | ✅ Cloudflare 全球 CDN |
| 免费额度 | 100GB 流量/月 | 无限流量 + 无限请求 |
| 免备案 | ✅ | ✅ |
| 部署 Next.js SSR | 原生支持 | ✅ 通过 OpenNext 适配 |

---

## 部署架构

```
你的代码 → GitHub → Cloudflare Pages（自动构建）
                              ↓
                      OpenNext Cloudflare Adapter
                              ↓
                  Cloudflare Workers (workerd 运行时)
                              ↓
                    Cloudflare 全球 CDN 边缘节点
                              ↓
                    中国大陆用户也能快速访问 ✅
```

---

## 第 1 步：注册 Cloudflare 账号（你已完成）

打开 https://dash.cloudflare.com/sign-up 完成注册。

---

## 第 2 步：把代码推到 GitHub

选择 GitHub 仓库 `1275519085gg-spec/taibu` 和分支 `main`。

---

## 第 3 步：在 Cloudflare Pages 创建项目

1. 打开 https://dash.cloudflare.com/
2. 左侧菜单 → **Workers & Pages** → **Create**
3. 选择 **Pages** → **Connect to Git**
4. 授权 Cloudflare 访问你的 GitHub
5. 选择你刚才创建的仓库 `mingai-app`
6. 点 **Begin setup**

### 3.1 构建设置

- **Project name**：填你想要的名字（决定 pages.dev 子域名），如 `mingai-app`
- **Production branch**：填 `main`
- **Framework preset**：选 **None**（Cloudflare 对 Next.js 没有官方预设，我们用自定义命令）
- **Build command**：`pnpm build:cloudflare`
- **Build output directory**：`.open-next/assets`

### 3.2 环境变量（必须配！）

点 **Environment variables (advanced)**，添加以下变量：

#### Supabase 配置（必填）

| 变量名 | 值（从你的 .env 复制） |
|--------|---------------------|
| `SUPABASE_URL` | 在部署平台填写自己的值 |
| `SUPABASE_ANON_KEY` | 在部署平台填写自己的值 |
| `SUPABASE_SECRET_KEY` | 在部署平台填写自己的值 |
| `SUPABASE_SYSTEM_ADMIN_EMAIL` | 在部署平台填写自己的值 |
| `SUPABASE_SYSTEM_ADMIN_PASSWORD` | 在部署平台填写自己的值 |
| `SUPABASE_DB_URL` | 在部署平台填写自己的值 |

#### 安全密钥（必填）

| 变量名 | 值 |
|--------|-----|
| `INTERNAL_API_SECRET` | 在部署平台填写自己的值 |
| `CRON_SECRET` | 在部署平台填写自己的值 |
| `MCP_JWT_SECRET` | 在部署平台填写自己的值 |

#### AI API（必填，至少配一个）

| 变量名 | 值 |
|--------|-----|
| `NEWAPI_BASE_URL` | `https://api.minimax.io/v1` |
| `NEWAPI_API_KEY` | 在部署平台填写自己的值 |
| `GEMINI_API_KEY` | 在部署平台填写自己的值 |

#### MCP / 品牌（暂时可空）

| 变量名 | 值（暂时） |
|--------|----------|
| `MCP_HOST` | `0.0.0.0` |
| `MCP_ALLOWED_ORIGINS` | `https://你的项目名.pages.dev` |
| `MCP_ISSUER_URL` | `https://你的项目名.pages.dev` |
| `TAIBU_SITE_URL` | `https://你的项目名.pages.dev` |
| `LINUXDO_CLIENT_ID` | （留空） |
| `LINUXDO_CLIENT_SECRET` | 在部署平台填写自己的值 |

#### 知识库

| 变量名 | 值 |
|--------|-----|
| `VECTOR_SEARCH_ENABLED` | `false` |

7. 点 **Save and Deploy**

---

## 第 4 步：等待构建

构建通常需要 **3-8 分钟**（OpenNext + Next.js SSR + API routes 全打包）。

看日志：
- Cloudflare Dashboard → Pages → 你的项目 → **View build**
- 看到 "OpenNext build complete" + "Deployment successful" = 成功

---

## 第 5 步：拿到网址

部署成功后，你的网址是：

```
https://你的项目名.pages.dev
```

例如 `https://mingai-app.pages.dev`。

**这就是你能发给别人的公网网址！**

---

## 第 6 步：验证

1. 打开 `https://你的项目名.pages.dev/naming`
2. 应该看到"宝宝起名"页面
3. 使用自己的测试账号登录。
4. 测一次起名

---

## 常见问题

### Q1：构建失败 `Cannot find module '@opennextjs/cloudflare'`
**A**：本地 `pnpm install` 没跑成功。我已经帮你装好了，但你需要在 GitHub push 前再 `pnpm install` 一次。

### Q2：部署后页面 500
**A**：通常是环境变量没配全。看 Cloudflare → Pages → Functions → Logs。

### Q3：起名报"AI 调用失败"
**A**：检查 `NEWAPI_API_KEY` 或 `GEMINI_API_KEY` 是否配置。

### Q4：想绑定自己的域名
**A**：Cloudflare Dashboard → Pages → Custom domains → 添加域名 → 按提示配 DNS。

### Q5：每次改动怎么更新线上？
**A**：在本地 `git push` → Cloudflare 自动触发部署，3-5 分钟后线上自动更新。

### Q6：AGPL 合规
**A**：起名页面底部已经写了"基于太卜开源项目"，符合 AGPL-3.0。

---

## 回滚方案

如果部署后出问题：

```bash
# Cloudflare Dashboard → Pages → Deployments → 找到上一个成功的部署 → 点 "..." → "Rollback to this deploy"
```

---

## 下一步

- [ ] 部署成功
- [ ] 拿到 pages.dev 网址
- [ ] 测试登录
- [ ] 测试起名功能
- [ ] （可选）绑定自己的域名
- [ ] （可选）接 Cloudflare Analytics
