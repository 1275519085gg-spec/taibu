/**
 * 宝宝起名页面
 *
 * 设计思路：
 * - 复用现有 AI 调用能力（src/lib/ai/ai.ts）
 * - 表单输入：姓氏、生辰、性别、字数偏好
 * - 输出：20 个候选名字，前 5 个免费预览，剩余 15 个付费解锁
 *
 * 'use client' 标记说明：
 * - 表单交互 + 流式输出展示需要在客户端运行
 */
'use client';

import { useState, FormEvent } from 'react';
import { Loader2, Lock, Sparkles } from 'lucide-react';
import { SoundWaveLoader } from '@/components/ui/SoundWaveLoader';
import { useToast } from '@/components/ui/Toast';
import type { Gender } from '@/types';

type NameCharCount = 1 | 2;

interface NameItem {
    full: string;        // 完整名（如"梓涵"）
    surname: string;     // 姓
    given: string;       // 名
    pinyin: string;      // 拼音
    meaning: string;     // 字义解释
    wuxing: string;      // 五行属性
    reason: string;      // 为何匹配此命格
}

const DEFAULT_NAME_PROMPT_HEADER = `你是一位精通中国传统命理与现代起名的专家，擅长根据新生儿的生辰八字、五行喜忌、姓氏音韵来起名。

【命名原则】
1. 名字必须配合八字五行喜用神，弥补命格所喜
2. 读音要流畅顺口，避免谐音歧义
3. 字形结构美观，笔画有疏密变化
4. 字义积极向上，体现父母期望
5. 避免与名人伟人重名

【输出格式】（严格 JSON）
{
  "names": [
    {
      "full": "完整姓名（姓+名）",
      "surname": "姓",
      "given": "名",
      "pinyin": "姓名拼音（带声调）",
      "meaning": "字义解读（30-50字）",
      "wuxing": "五行属性（如：木木、含水）",
      "reason": "为何匹配此命格（30-50字）"
    }
  ]
}

【严格要求】
- 一次性返回恰好 20 个候选名字
- 不要任何开场白、解释、Markdown 包裹，直接输出 JSON`;

export default function NamingPage() {
    const { showToast } = useToast();
    const [surname, setSurname] = useState('');
    const [gender, setGender] = useState<Gender>('male');
    const [birthYear, setBirthYear] = useState<number>(new Date().getFullYear());
    const [birthMonth, setBirthMonth] = useState<number>(1);
    const [birthDay, setBirthDay] = useState<number>(1);
    const [birthHour, setBirthHour] = useState<number>(12);
    const [charCount, setCharCount] = useState<NameCharCount>(2);
    const [avoidChars, setAvoidChars] = useState('');
    const [isGenerating, setIsGenerating] = useState(false);
    const [rawStream, setRawStream] = useState('');
    const [names, setNames] = useState<NameItem[]>([]);
    const [paidUnlocked, setPaidUnlocked] = useState(false);

    const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
        event.preventDefault();
        if (!surname.trim()) {
            showToast('error', '请先填写姓氏');
            return;
        }
        if (surname.length > 4) {
            showToast('error', '姓氏过长（最多 4 个字）');
            return;
        }

        setIsGenerating(true);
        setRawStream('');
        setNames([]);
        setPaidUnlocked(false);

        const prompt = buildPrompt();

        try {
            const response = await fetch('/api/naming', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    prompt,
                    surname: surname.trim(),
                    gender,
                    birthYear,
                    birthMonth,
                    birthDay,
                    birthHour,
                    charCount,
                }),
            });

            if (!response.ok) {
                const err = await response.json().catch(() => ({ error: '生成失败' }));
                throw new Error(err.error || `HTTP ${response.status}`);
            }

            const reader = response.body?.getReader();
            const decoder = new TextDecoder();
            let buffer = '';
            let assembled = '';

            if (!reader) {
                throw new Error('无法读取响应');
            }

            while (true) {
                const { done, value } = await reader.read();
                if (done) break;

                buffer += decoder.decode(value, { stream: true });
                const lines = buffer.split('\n');
                buffer = lines.pop() ?? '';

                for (const line of lines) {
                    if (!line.startsWith('data: ')) continue;
                    const payload = line.slice(6).trim();
                    if (payload === '[DONE]') continue;
                    try {
                        const evt = JSON.parse(payload);
                        if (evt.type === 'text-delta' && typeof evt.delta === 'string') {
                            assembled += evt.delta;
                            setRawStream(assembled);
                        } else if (evt.type === 'error') {
                            throw new Error(evt.error || 'AI 返回错误');
                        }
                    } catch (e) {
                        if (e instanceof Error && e.message !== 'AI 返回错误') {
                            // JSON 解析失败忽略，非致命
                        } else {
                            throw e;
                        }
                    }
                }
            }

            const parsed = parseNames(assembled);
            if (parsed.length === 0) {
                throw new Error('未解析到候选名字，请重试');
            }
            setNames(parsed);
            showToast('success', `已生成 ${parsed.length} 个候选名字`);
        } catch (err) {
            const message = err instanceof Error ? err.message : '生成失败';
            showToast('error', message);
        } finally {
            setIsGenerating(false);
        }
    };

    const handleUnlock = () => {
        // TODO: 接入微信支付 / Stripe 后，把这里改为真实支付流程
        // 当前为演示：点击后立即解锁
        setPaidUnlocked(true);
        showToast('success', '已解锁全部名字（演示版）');
    };

    const visibleNames = paidUnlocked ? names : names.slice(0, 5);
    const lockedCount = Math.max(0, names.length - 5);

    return (
        <div className="min-h-screen bg-background pb-12">
            <header className="px-4 md:px-8 pt-6 pb-3">
                <h1 className="text-2xl md:text-3xl font-bold text-foreground">宝宝起名</h1>
                <p className="text-sm text-muted-foreground mt-1">
                    结合生辰八字、五行喜忌、AI 智能起名 · 前 5 个免费看
                </p>
            </header>

            <main className="px-4 md:px-8 max-w-3xl mx-auto space-y-6">
                <form onSubmit={handleSubmit} className="bg-card rounded-lg p-5 md:p-6 shadow-sm border border-border space-y-4">
                    <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
                        <Field label="姓氏（必填）">
                            <input
                                type="text"
                                value={surname}
                                onChange={(e) => setSurname(e.target.value)}
                                maxLength={4}
                                placeholder="如：李"
                                className="input-base"
                                required
                            />
                        </Field>

                        <Field label="性别">
                            <div className="flex gap-2">
                                {(['male', 'female'] as Gender[]).map((g) => (
                                    <button
                                        key={g}
                                        type="button"
                                        onClick={() => setGender(g)}
                                        className={`flex-1 py-2 rounded-md border text-sm transition ${
                                            gender === g
                                                ? 'bg-primary text-primary-foreground border-primary'
                                                : 'bg-background text-foreground border-border hover:bg-muted'
                                        }`}
                                    >
                                        {g === 'male' ? '男宝' : '女宝'}
                                    </button>
                                ))}
                            </div>
                        </Field>
                    </div>

                    <Field label="出生时间">
                        <div className="grid grid-cols-4 gap-2">
                            <NumberInput value={birthYear} onChange={setBirthYear} min={1950} max={2030} placeholder="年" />
                            <NumberInput value={birthMonth} onChange={setBirthMonth} min={1} max={12} placeholder="月" />
                            <NumberInput value={birthDay} onChange={setBirthDay} min={1} max={31} placeholder="日" />
                            <NumberInput value={birthHour} onChange={setBirthHour} min={0} max={23} placeholder="时" />
                        </div>
                        <p className="text-xs text-muted-foreground mt-1">
                            用于推算生辰八字，越精确起名越准；不确定时随时辰可不填（按午时 12 点推算）
                        </p>
                    </Field>

                    <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
                        <Field label="名字字数">
                            <div className="flex gap-2">
                                {([1, 2] as NameCharCount[]).map((c) => (
                                    <button
                                        key={c}
                                        type="button"
                                        onClick={() => setCharCount(c)}
                                        className={`flex-1 py-2 rounded-md border text-sm transition ${
                                            charCount === c
                                                ? 'bg-primary text-primary-foreground border-primary'
                                                : 'bg-background text-foreground border-border hover:bg-muted'
                                        }`}
                                    >
                                        {c === 1 ? '单字名' : '双字名'}
                                    </button>
                                ))}
                            </div>
                        </Field>

                        <Field label="忌用字（可选）">
                            <input
                                type="text"
                                value={avoidChars}
                                onChange={(e) => setAvoidChars(e.target.value)}
                                placeholder="如：父辈用字"
                                className="input-base"
                            />
                        </Field>
                    </div>

                    <button
                        type="submit"
                        disabled={isGenerating}
                        className="w-full py-3 bg-primary text-primary-foreground rounded-md font-medium flex items-center justify-center gap-2 hover:opacity-90 disabled:opacity-60 disabled:cursor-not-allowed transition"
                    >
                        {isGenerating ? (
                            <>
                                <Loader2 className="w-4 h-4 animate-spin" />
                                AI 起名中…
                            </>
                        ) : (
                            <>
                                <Sparkles className="w-4 h-4" />
                                生成 20 个候选名
                            </>
                        )}
                    </button>
                </form>

                {isGenerating && !names.length && (
                    <div className="bg-card rounded-lg p-8 border border-border flex flex-col items-center gap-3">
                        <SoundWaveLoader />
                        <p className="text-sm text-muted-foreground">AI 正在为你推算八字喜忌并起名…</p>
                    </div>
                )}

                {names.length > 0 && (
                    <section className="space-y-3">
                        <div className="flex items-center justify-between">
                            <h2 className="text-lg font-semibold text-foreground">
                                候选名字（{names.length}）
                            </h2>
                            {!paidUnlocked && (
                                <span className="text-xs text-muted-foreground">
                                    前 5 个免费 · 剩余 {lockedCount} 个付费解锁
                                </span>
                            )}
                        </div>

                        <ul className="space-y-2">
                            {visibleNames.map((n, i) => (
                                <NameCard key={`${n.full}-${i}`} item={n} index={i} />
                            ))}
                        </ul>

                        {!paidUnlocked && lockedCount > 0 && (
                            <div className="bg-card border border-border rounded-lg p-5 text-center space-y-3">
                                <div className="flex items-center justify-center gap-2 text-foreground font-medium">
                                    <Lock className="w-4 h-4" />
                                    还有 {lockedCount} 个名字待解锁
                                </div>
                                <p className="text-sm text-muted-foreground">
                                    一次性解锁全部名字 + 详细解读（9.9 元）
                                </p>
                                <button
                                    type="button"
                                    onClick={handleUnlock}
                                    className="w-full md:w-auto md:px-8 py-2.5 bg-primary text-primary-foreground rounded-md font-medium hover:opacity-90 transition"
                                >
                                    解锁全部（演示）
                                </button>
                                <p className="text-xs text-muted-foreground">
                                    生产环境将接入微信支付 / Stripe，届时此处为真实付款
                                </p>
                            </div>
                        )}
                    </section>
                )}

                {rawStream && !names.length && !isGenerating && (
                    <details className="bg-muted/30 rounded-lg p-4 text-xs">
                        <summary className="cursor-pointer text-muted-foreground">查看原始响应（调试）</summary>
                        <pre className="mt-2 whitespace-pre-wrap break-all text-foreground/80">
                            {rawStream}
                        </pre>
                    </details>
                )}
            </main>

            <footer className="px-4 md:px-8 max-w-3xl mx-auto pt-8 text-xs text-muted-foreground text-center space-y-1">
                <p>本服务基于开源项目 <a href="https://github.com/hhszzzz/taibu" target="_blank" rel="noopener noreferrer" className="underline">太卜 (taibu)</a>，遵循 AGPL-3.0 协议</p>
                <p>起名结果仅供参考娱乐，不构成人生决策建议</p>
            </footer>
        </div>
    );
}

function Field({ label, children }: { label: string; children: React.ReactNode }) {
    return (
        <div className="space-y-1.5">
            <label className="block text-sm font-medium text-foreground">{label}</label>
            {children}
        </div>
    );
}

function NumberInput({
    value,
    onChange,
    min,
    max,
    placeholder,
}: {
    value: number;
    onChange: (v: number) => void;
    min: number;
    max: number;
    placeholder: string;
}) {
    return (
        <input
            type="number"
            value={value || ''}
            onChange={(e) => {
                const n = parseInt(e.target.value, 10);
                onChange(Number.isNaN(n) ? 0 : Math.min(max, Math.max(min, n)));
            }}
            min={min}
            max={max}
            placeholder={placeholder}
            className="input-base text-center"
        />
    );
}

function NameCard({ item, index }: { item: NameItem; index: number }) {
    return (
        <li className="bg-card border border-border rounded-lg p-4 flex gap-4 items-start">
            <div className="flex-shrink-0 w-8 h-8 rounded-full bg-primary/10 text-primary flex items-center justify-center text-sm font-bold">
                {index + 1}
            </div>
            <div className="flex-1 min-w-0 space-y-1.5">
                <div className="flex items-baseline gap-2 flex-wrap">
                    <span className="text-xl font-bold text-foreground">{item.full}</span>
                    <span className="text-sm text-muted-foreground">{item.pinyin}</span>
                    <span className="text-xs px-2 py-0.5 rounded bg-muted text-muted-foreground">
                        {item.wuxing}
                    </span>
                </div>
                <p className="text-sm text-foreground/90 leading-relaxed">
                    <span className="text-muted-foreground">字义：</span>
                    {item.meaning}
                </p>
                <p className="text-sm text-foreground/90 leading-relaxed">
                    <span className="text-muted-foreground">命理：</span>
                    {item.reason}
                </p>
            </div>
        </li>
    );
}

function buildPrompt(): string {
    return DEFAULT_NAME_PROMPT_HEADER;
}

function parseNames(raw: string): NameItem[] {
    // AI 返回的内容可能夹带 markdown ```json ... ```，先剥离
    let text = raw.trim();
    const fenced = text.match(/```(?:json)?\s*([\s\S]+?)```/);
    if (fenced) {
        text = fenced[1].trim();
    }

    // 提取首个 { ... } JSON 块
    const firstBrace = text.indexOf('{');
    const lastBrace = text.lastIndexOf('}');
    if (firstBrace === -1 || lastBrace === -1 || lastBrace <= firstBrace) {
        return [];
    }
    const json = text.slice(firstBrace, lastBrace + 1);

    try {
        const data = JSON.parse(json) as { names?: NameItem[] };
        if (!data?.names || !Array.isArray(data.names)) return [];
        return data.names.filter((n) => n?.full && n?.given && n?.pinyin);
    } catch {
        return [];
    }
}