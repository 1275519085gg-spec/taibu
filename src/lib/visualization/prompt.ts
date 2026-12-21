import type { ChartType } from '@/lib/visualization/chart-types';
import type { VisualizationSettings } from '@/lib/visualization/settings';
import {
    formatChartStyleLabel,
    formatVisualizationDimensions,
} from '@/lib/visualization/settings';

const CHART_PROMPT_HINTS: Record<ChartType, string> = {
    life_fortune_trend: '适合展示大运/流年趋势。data 字段结构：{ currentAge（数字，命主当前年龄）, currentYear（数字，当前年份）, periods（数组，每个元素含 label、startAge、endAge、startYear、endYear、scores（对象，至少含 career/wealth/love/health，值为0-100整数）、summary（字符串）、highlights（字符串数组）、warnings（字符串数组） ）, lifeHighlight（含 bestPeriod、currentStatus、nextTurningPoint） }。scores 字段不可省略，每个 period 必须提供有效的数值分数。',
    fortune_radar: '适合展示当前多维评分，data 需包含 period、scores、overallScore、overallLabel、topAdvice。',
    wuxing_energy: '适合展示五行能量分布，data 需包含 elements、favorableElement、unfavorableElement、advice、interactions。',
    life_timeline: '适合展示人生关键节点，data 需包含 currentAge（数字）、milestones（数组）。每个 milestone 必须包含：age（数字）、year（数字）、label（4-10字的阶段名称，如"学业奠基期"）、type（positive/negative/neutral/turning/peak）、icon（emoji）、summary（15-30字的简短描述）、detail（50-100字的详细解读，或 null）。',
    personality_petal: '适合展示人格特质花瓣图，data 需包含 traits、topTraits、summary。',
    fortune_calendar: '适合展示月度/年度运势日历热力图，data 需包含 year、month、days（每日 overallScore + level）、monthSummary。',
    compatibility_gauge: '适合展示关系兼容度，data 需包含 overallScore、overallLabel、dimensions、highlights、challenges、advice。',
    divination_verdict: '适合展示占卜吉凶判断，data 需包含 verdict、verdictScore、confidence、question、keyFactors、actionAdvice。',
    mbti_spectrum: '适合展示 MBTI 性格分析，data 需包含 type、typeName、dimensions（EI/SN/TF/JP）、traits。',
    tarot_elements: '适合展示塔罗元素能量分布，data 需包含 elements（fire/water/air/earth）、keywords、positions、coreCard。',
    yearly_sparklines: '适合展示年度各维度月度走势，data 需包含 year、dimensions（每个含 key、label、currentScore、monthlyScores）。',
    physiognomy_annotation: '适合展示面相/手相特征标注。data 结构：{ type: "face"|"palm", overallAssessment: string, annotations: Array<{ region: string, label: string, rating: "positive"|"negative"|"neutral", position: { x: number, y: number }, detail: string }> }。position.x/y 为 0-100 的坐标（SVG 100×100 坐标系）：手相布局参考——生命线约(35,70)、感情线约(50,30)、智慧线约(50,50)、命运线约(50,60)、太阳线约(65,45)；面相布局参考——额头(50,15)、眼睛(40,35)/(60,35)、鼻子(50,55)、嘴(50,72)、下巴(50,85)。每个 annotation 的 position 字段必须提供，不可省略。',
    fortune_comparison: '适合展示运势对比柱状图，data 需包含 periodA、periodB、dimensions（含 scoreA/scoreB/change）、summary。',
    cross_system: '适合展示多体系共识分析，data 需包含 systems、consensus、conflicts、overallAdvice。',
    dream_association: '适合展示解梦意象关联网络，data 需包含 nodes、edges、coreInterpretation。',
};

export function buildVisualizationPreferencePrompts(settings?: VisualizationSettings) {
    if (!settings) {
        return {
            dimensionsPrompt: null,
            dayunPrompt: null,
            chartStylePrompt: null,
        };
    }

    return {
        dimensionsPrompt: settings.selectedDimensions?.length
            ? `在进行运势分析时，请重点关注以下维度并提供评分：${formatVisualizationDimensions(settings.selectedDimensions)}。`
            : null,
        dayunPrompt: typeof settings.dayunDisplayCount === 'number'
            ? `涉及大运分析时，仅展开最关键的 ${settings.dayunDisplayCount} 个大运周期，不要默认铺开更多周期。`
            : null,
        chartStylePrompt: settings.chartStyle
            ? `如果需要输出图表说明、可视化建议或结构化呈现，请优先采用${formatChartStyleLabel(settings.chartStyle)}。`
            : null,
    };
}

export function buildVisualizationOutputContractPrompt(allowedChartTypes: ChartType[] = []) {
    const lines: string[] = [];

    if (allowedChartTypes.length > 0) {
        // 有明确数据源 mention → 强制输出对应图表
        lines.push('【重要】请在分析中输出至少一个 ```chart 代码块。');
        lines.push('代码块内部必须是合法 JSON，包含 chartType、title、data 字段。');
        lines.push('请使用以下图表类型：');
        for (const chartType of allowedChartTypes) {
            lines.push(`- ${chartType}: ${CHART_PROMPT_HINTS[chartType] || '请严格遵守对应 chartType 的 JSON 结构。'}`);
        }
    } else {
        // 仅 vizSettings 触发 → 可选输出
        lines.push('当你的分析适合用图表表达时，请输出 ```chart 代码块。');
        lines.push('代码块内部必须是合法 JSON，包含 chartType、title、data 字段。');
    }

    lines.push('不要输出注释、省略号或无法解析的占位字段。');
    lines.push('优先给出最有价值的 1-2 个图表。');
    return lines.join('\n');
}
