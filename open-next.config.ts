import { defineCloudflareConfig } from "@opennextjs/cloudflare";

// 使用全部默认配置（推荐用于初次部署）
// 如需自定义缓存策略、tag cache、queue 等，可在此传入 CloudflareOverrides
export default defineCloudflareConfig();
