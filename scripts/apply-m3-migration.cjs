/**
 * apply-m3-migration.cjs
 *
 * 一次性脚本：用 pg 直连 Supabase 跑一个 migration SQL。
 * - 不打印任何 secret / DB URL
 * - 自动重试（pg 直连偶发 Connection terminated）
 * - 跑完打印校验
 *
 * 用法：
 *   node --env-file=.env scripts/apply-m3-migration.cjs <migration-file>
 */

const fs = require('node:fs');
const path = require('node:path');
const { Client } = require('pg');

async function runWithRetry(migrationSql, sqlPath) {
  const dbUrl = process.env.SUPABASE_DB_URL;
  if (!dbUrl) { console.error('❌ SUPABASE_DB_URL 未在 .env 中设置'); process.exit(2); }

  let host = '(unknown)';
  try {
    const u = new URL(dbUrl.replace(/^postgresql:/, 'http:'));
    host = u.host;
  } catch (_) {}
  console.log(`migration: ${path.basename(sqlPath)}`);
  console.log(`db host  : ${host}`);
  console.log(`sql bytes: ${Buffer.byteLength(migrationSql)}`);

  const MAX_ATTEMPTS = 5;
  for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt++) {
    const client = new Client({ connectionString: dbUrl, statement_timeout: 0 });
    try {
      await client.connect();
      console.log(`connected ✓ (attempt ${attempt})`);
      await client.query(migrationSql);
      console.log('SQL 执行成功 ✓');
      await client.end();
      return;
    } catch (err) {
      await client.end().catch(() => {});
      const msg = String(err?.message || err);
      const isTransient = /Connection terminated|ECONNRESET|ETIMEDOUT|ENOTFOUND|too many connections/i.test(msg);
      console.warn(`attempt ${attempt}/${MAX_ATTEMPTS} failed: ${msg}`);
      if (!isTransient || attempt === MAX_ATTEMPTS) {
        console.error('❌ 放弃重试，错误为：', msg);
        process.exit(1);
      }
      const backoffMs = 800 * attempt;
      console.log(`  ↳ ${backoffMs}ms 后重试 ...`);
      await new Promise((r) => setTimeout(r, backoffMs));
    }
  }
}

async function main() {
  const sqlPath = process.argv[2];
  if (!sqlPath) {
    console.error('usage: node --env-file=.env scripts/apply-m3-migration.cjs <migration-file>');
    process.exit(2);
  }
  const abs = path.resolve(sqlPath);
  if (!fs.existsSync(abs)) {
    console.error(`❌ migration 文件不存在: ${abs}`);
    process.exit(2);
  }
  const sql = fs.readFileSync(abs, 'utf8').trim();
  if (!sql) { console.error('❌ migration 文件为空'); process.exit(2); }

  await runWithRetry(sql, abs);
}

main();
