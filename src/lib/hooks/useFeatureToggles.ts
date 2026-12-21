/**
 * 功能模块开关 Hook
 *
 * 浏览器侧 server state 统一走 app bootstrap query。
 */
'use client';

import { useCallback } from 'react';
import { useAppBootstrap } from '@/lib/hooks/useAppBootstrap';

type FeatureTogglesState = {
  isLoading: boolean;
  loaded: boolean;
  error: Error | null;
  isFeatureEnabled: (featureId: string) => boolean;
  refresh: () => Promise<void>;
};

type UseFeatureTogglesOptions = {
  enabled?: boolean;
};

export function useFeatureToggles(options: UseFeatureTogglesOptions = {}): FeatureTogglesState {
  const enabled = options.enabled ?? true;
  const bootstrap = useAppBootstrap({ enabled });
  const toggles = bootstrap.data.featureToggles;
  const togglesLoaded = bootstrap.data.featureTogglesLoaded;
  const togglesUnavailable = enabled
    && !togglesLoaded
    && bootstrap.hasBootstrapData
    && !(bootstrap.error instanceof Error);
  const effectiveTogglesLoaded = togglesLoaded || togglesUnavailable;
  const bootstrapPending = enabled
    && !effectiveTogglesLoaded
    && !bootstrap.hasBootstrapData
    && !(bootstrap.error instanceof Error);
  const toggleError = !effectiveTogglesLoaded && !bootstrapPending
    ? (
      bootstrap.error instanceof Error && !bootstrap.hasBootstrapData
        ? bootstrap.error
        : new Error(bootstrap.data.featureTogglesErrorMessage || '功能状态加载失败')
    )
    : null;

  const refresh = useCallback(async () => {
    await bootstrap.refresh();
  }, [bootstrap]);

  const isFeatureEnabled = useCallback(
    (featureId: string) => {
      if (!enabled || !effectiveTogglesLoaded) {
        return false;
      }

      return togglesLoaded ? toggles[featureId] !== true : true;
    },
    [effectiveTogglesLoaded, enabled, toggles, togglesLoaded],
  );

  return {
    isLoading: enabled ? (bootstrapPending || (bootstrap.isLoading && !togglesUnavailable)) : false,
    loaded: enabled ? effectiveTogglesLoaded : true,
    error: enabled ? toggleError : null,
    isFeatureEnabled,
    refresh,
  };
}
