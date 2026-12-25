import type { NextConfig } from "next";

const nextConfig: NextConfig = {
    // 注意：之前是 output: 'standalone'（Docker 部署用）
    // 部署到 Cloudflare Pages 时由 OpenNext 接管构建输出，不需要 standalone
    // 当前本地 dev 用 next dev，不需要 standalone
    images: {
        remotePatterns: [
            {
                protocol: 'https',
                hostname: 'gdaaipkdmwxkvgesknsp.supabase.co',
                port: '',
                pathname: '/storage/v1/object/public/**',
            },
            {
                protocol: 'https',
                hostname: 'qecagodiennwgwoxicug.supabase.co',
                port: '',
                pathname: '/storage/v1/object/public/**',
            },
            {
                protocol: 'https',
                hostname: 'connect.linux.do',
                port: '',
                pathname: '/**',
            },
            {
                protocol: 'https',
                hostname: 'linux.do',
                port: '',
                pathname: '/**',
            },
        ],
    },
    async headers() {
        return [
            {
                source: '/(.*)',
                headers: [
                    { key: 'X-Frame-Options', value: 'DENY' },
                    { key: 'X-Content-Type-Options', value: 'nosniff' },
                    { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
                ],
            },
            {
                source: '/api/auth/oneauth/callback',
                headers: [{ key: 'Referrer-Policy', value: 'no-referrer' }],
            },
        ];
    },
};

export default nextConfig;
