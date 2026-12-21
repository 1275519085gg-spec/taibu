'use client';

import { useMemo } from 'react';
import type { PersonalityPetalData } from '@/lib/visualization/chart-types';
import { useChartEntrance, CHART_ENTRANCE_BASE, CHART_ENTRANCE_ACTIVE } from '@/components/visualization/shared/useChartEntrance';
import ChartEmpty from '@/components/visualization/shared/ChartEmpty';

interface PersonalityPetalProps {
  data: PersonalityPetalData;
  compact?: boolean;
  className?: string;
}

const PETAL_COLORS = ['#3b82f6', '#22c55e', '#f59e0b', '#ef4444', '#8b5cf6', '#ec4899'];
const DEFAULT_TRAIT_LABELS = ['创造力', '直觉力', '情感力', '意志力', '表达力', '洞察力', '领导力', '适应力'];

function polarToCartesian(cx: number, cy: number, r: number, angleDeg: number) {
  const rad = ((angleDeg - 90) * Math.PI) / 180;
  return { x: cx + r * Math.cos(rad), y: cy + r * Math.sin(rad) };
}

type NormalizedTrait = { key: string; label: string; score: number; description: string };

function normalizeTrait(raw: unknown, index: number): NormalizedTrait {
  const defaultLabel = DEFAULT_TRAIT_LABELS[index] ?? `特质${index + 1}`;
  // 纯数字 → 当作 score
  if (typeof raw === 'number') {
    return { key: defaultLabel, label: defaultLabel, score: raw, description: '' };
  }
  if (!raw || typeof raw !== 'object') {
    return { key: defaultLabel, label: defaultLabel, score: 50, description: '' };
  }
  const v = raw as Record<string, unknown>;
  const label = (
    (typeof v.label === 'string' && v.label.trim()) ||
    (typeof v.name === 'string' && v.name.trim()) ||
    (typeof v.title === 'string' && v.title.trim()) ||
    (typeof v.trait === 'string' && v.trait.trim()) ||
    (typeof v.key === 'string' && v.key.trim()) ||
    defaultLabel
  );
  const scoreRaw = v.score ?? v.value ?? v.level ?? v.strength;
  const score = typeof scoreRaw === 'number' ? scoreRaw : (typeof scoreRaw === 'string' ? parseFloat(scoreRaw) || 50 : 50);
  return { key: label, label, score: Math.max(0, Math.min(100, score)), description: (v.description as string) ?? '' };
}

export default function PersonalityPetal({ data, compact = false, className = '' }: PersonalityPetalProps) {
  const { ref, entered } = useChartEntrance();
  const rawTraits = data.data.traits;
  // 兼容：数组（含纯数字）/ 对象（{"创造力":{score:85}} 或 {"0":{score:85}}）
  const traits: NormalizedTrait[] = useMemo(() => {
    if (Array.isArray(rawTraits)) {
      return rawTraits.map((t, i) => normalizeTrait(t, i));
    }
    if (rawTraits && typeof rawTraits === 'object') {
      return Object.entries(rawTraits as Record<string, unknown>).map(([key, val], i) => {
        const v = (val && typeof val === 'object') ? val as Record<string, unknown> : {};
        const label = (typeof v.label === 'string' && v.label.trim())
          || (typeof v.name === 'string' && v.name.trim())
          // key 是中文特质名时直接用，是纯数字时换为默认标签
          || (/^\d+$/.test(key) ? (DEFAULT_TRAIT_LABELS[i] ?? `特质${i + 1}`) : key);
        const scoreRaw = v.score ?? v.value ?? (typeof val === 'number' ? val : undefined);
        const score = typeof scoreRaw === 'number' ? scoreRaw : (typeof scoreRaw === 'string' ? parseFloat(scoreRaw) || 50 : 50);
        return { key: label, label, score: Math.max(0, Math.min(100, score)), description: (v.description as string) ?? '' };
      });
    }
    return [];
  }, [rawTraits]);

  const petalData = useMemo(() => {
    if (traits.length === 0) return [];
    const cx = 150;
    const cy = 150;
    const maxR = 100;
    const angleStep = 360 / traits.length;

    return traits.map((trait, i) => {
      const angle = i * angleStep;
      const r = (trait.score / 100) * maxR;
      const pos = polarToCartesian(cx, cy, r, angle);
      const labelPos = polarToCartesian(cx, cy, maxR + 25, angle);
      return { ...trait, _key: `${trait.label}-${i}`, color: PETAL_COLORS[i % PETAL_COLORS.length], angle, r, x: pos.x, y: pos.y, labelX: labelPos.x, labelY: labelPos.y };
    });
  }, [traits]);

  const pathD = useMemo(() => {
    if (petalData.length === 0) return '';
    const points = petalData.map((p) => `${p.x},${p.y}`).join(' L ');
    return `M ${points} Z`;
  }, [petalData]);

  if (traits.length === 0) {
    return <ChartEmpty message="暂无性格特质数据" />;
  }

  return (
    <div ref={ref} className={`space-y-4 ${CHART_ENTRANCE_BASE} ${entered ? CHART_ENTRANCE_ACTIVE : ''} ${className}`}>
      <svg viewBox="0 0 300 300" className="w-full max-w-[280px] mx-auto">
        {/* Grid circles */}
        {[20, 40, 60, 80, 100].map((r) => (
          <circle
            key={r}
            cx={150}
            cy={150}
            r={r}
            fill="none"
            stroke="var(--color-border)"
            strokeWidth={0.5}
            opacity={0.3}
          />
        ))}

        {/* Grid lines */}
        {petalData.map((p) => (
          <line
            key={p._key}
            x1={150}
            y1={150}
            x2={p.labelX}
            y2={p.labelY}
            stroke="var(--color-border)"
            strokeWidth={0.5}
            opacity={0.3}
          />
        ))}

        {/* Petal shape */}
        <path
          d={pathD}
          fill="var(--color-accent)"
          fillOpacity={0.25}
          stroke="var(--color-accent)"
          strokeWidth={2}
        />

        {/* Data points */}
        {petalData.map((p) => (
          <circle
            key={p._key}
            cx={p.x}
            cy={p.y}
            r={4}
            fill={p.color || 'var(--color-accent)'}
            stroke="var(--color-background)"
            strokeWidth={2}
          />
        ))}

        {/* Labels */}
        {petalData.map((p) => (
          <text
            key={p._key}
            x={p.labelX}
            y={p.labelY}
            textAnchor="middle"
            dominantBaseline="central"
            className="text-[10px] font-medium"
            fill="var(--color-foreground)"
          >
            {p.label}
          </text>
        ))}
      </svg>

      {/* Trait scores */}
      {!compact && (
        <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
          {petalData.map((trait) => (
            <div
              key={trait.label}
              className="flex items-center justify-between px-2.5 py-1.5 rounded-lg bg-[var(--color-background-secondary)]/40"
            >
              <span className="text-xs text-[var(--color-foreground)]">{trait.label}</span>
              <span
                className="text-xs font-bold tabular-nums"
                style={{ color: trait.color }}
              >
                {trait.score}
              </span>
            </div>
          ))}
        </div>
      )}
    </div>
  );
}
