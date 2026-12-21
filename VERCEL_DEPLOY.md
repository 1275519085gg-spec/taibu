# Vercel 部署指南（最小上线版）

> 适用：把当前的 Next.js 项目部署到 Vercel，让别人能通过公网域名访问。

## ⚠️ 部署前必做（重要）

本项目同时支持 Docker 部署和 Vercel 部署，两者构建方式不同：

- **Docker 部署**：`next.config.ts` 里 `output: 'standalone'` 是必需的（生成独立 server.js）
- **Vercel 部署**：Vercel 自动处理构建，**不需要** standalone，反而会因为它产生冗余

### 推荐做法：用 git 分支隔离

```bash
# 1) 创建专用部署分支（不要污染 main）
git checkout -b main

# 2) 在 main 分支里改 next.config.ts
#    把 output: 'standalone' 这一行注释掉或删掉
```

```diff
 const nextConfig: NextConfig = {
-  output: 'standalone',
   images: { ... },
```

```bash
# 3) 提交并推送到 GitHub
git add next.config.ts
git commit -m "chore: disable standalone output for Vercel"
git push -u origin main

# 4) 在 Vercel 部署这个分支
```

---

## 第一步：准备 GitHub 仓库

选择 GitHub 仓库 `1275519085gg-spec/taibu` 和分支 `main`。

---

## 第二步：Vercel 部署

1. 登录 https://vercel.com（用 GitHub 账号一键登录）
2. 点 **"Add New → Project"**
3. 选择刚才创建的 `taibu` 仓库，点 **Import**
4. 在配置页：
   - **Framework Preset**：自动识别为 Next.js，不用改
   - **Build Command**：保持默认 `next build`（或 vercel.json 里的 `pnpm build:core && next build`）
   - **Install Command**：保持默认 `pnpm install`
   - **Output Directory**：留空
5. 点 **"Environment Variables"**，把下面这些变量从你本地 `.env` 复制过来

### 必须配置的环境变量

#### Supabase（必须）

```
SUPABASE_URL=<your-value>
SUPABASE_ANON_KEY=<your-value>
SUPABASE_SECRET_KEY=<your-value>
SUPABASE_SYSTEM_ADMIN_EMAIL=<your-value>
SUPABASE_SYSTEM_ADMIN_PASSWORD=<your-value>
SUPABASE_DB_URL=<your-value>
```

#### 安全密钥（必须）

```
INTERNAL_API_SECRET=<your-value>
CRON_SECRET=<your-value>
MCP_JWT_SECRET=<your-value>
```

#### AI API（必须，至少配一个）

```
NEWAPI_BASE_URL=https://api.minimax.io/v1
NEWAPI_API_KEY=<your-value>
GEMINI_API_KEY=<your-value>
```

#### MCP 服务（暂时可以不要，不部署 MCP 时）

```
MCP_HOST=0.0.0.0
MCP_ALLOWED_ORIGINS=https://<你的-vercel-域名>.vercel.app
```

#### 品牌和 OAuth（可以先留空）

```
LINUXDO_CLIENT_ID=
LINUXDO_CLIENT_SECRET=<your-value>
MCP_ISSUER_URL=https://<你的-vercel-域名>.vercel.app
TAIBU_SITE_URL=https://<你的-vercel-域名>.vercel.app
```

#### 可选（暂不影响起名功能）

```
DIFY_API_KEY=<your-value>
AMAP_WEB_SERVICE_KEY=
```

6. 点 **Deploy**，等 3-5 分钟构建完成
7. 看到 "🎉 Your project has been deployed" 就成功了

---

## 第三步：验证起名功能

部署成功后：

1. 打开 `https://<你的项目名>.vercel.app/naming`
2. 应该看到"宝宝起名"页面
3. 填表单 → 点"生成 20 个候选名" → 应该看到 AI 流式输出名字
4. 如果报 500 或 AI 无响应，回到 Vercel 后台 → Deployments → 点最新一次 → 看 Functions 日志

---

## 第四步（可选）：绑定自定义域名

Vercel 提供 `*.vercel.app` 免费域名。如果你有自己的域名（mingai.fun 之类的）：

1. Vercel 后台 → 你的项目 → **Settings** → **Domains**
2. 输入你的域名，按提示配置 DNS（一般加一条 CNAME 记录到 `cname.vercel-dns.com`）
3. 几分钟内自动签发 SSL 证书

---

## 常见问题

### Q1：构建失败 `Module not found: Can't resolve '@/...'`
A：检查 `tsconfig.json` 里的 `paths` 配置（应该已经配好了）。

### Q2：部署成功但页面 500
A：通常是环境变量没配全。Vercel 后台 → Settings → Environment Variables 检查。改动后必须 **Redeploy**。

### Q3：起名页面报"AI 调用失败"
A：检查 `NEWAPI_API_KEY` 或 `GEMINI_API_KEY` 是否配置。Vercel 日志会显示具体哪个 AI 源失败。

### Q4：要不要部署 MCP 服务？
A：**不用**。Vercel 不适合跑 MCP（需要长连接/SSE）。MCP 服务用 Docker 单独部署到一台 VPS。

### Q5：AGPL 合规
A：你的网站底部已经写了"基于开源项目太卜 (taibu)"+ 链接，符合 AGPL-3.0 的网络服务使用条款。**生产环境部署时，源码链接需要改成你部署版本的仓库地址**（即 `https://github.com/1275519085gg-spec/taibu`）。

---

## 部署后的下一步

1. ✅ 起名页能跑通
2. 📝 公众号发第一篇文章（参考 `README` 里另一份公众号文章模板）
3. 💰 接入微信支付 / Stripe（参考 `src/app/api/credits/` 现有接口）
4. 📈 SEO 优化：在 `src/app/naming/page.tsx` 加 `<head>` 里的 metadata
5. 🔗 起名页底部加公众号二维码

---

## 回滚方案

如果 Vercel 部署出问题：

```bash
# 切回 main 分支继续本地开发
git checkout main
```

部署分支的所有改动都不会影响你本地的开发环境。