/**
 * 跨刷新持久化的会话存储工具
 *
 * 与 session-storage 行为一致，但额外写入 localStorage，使同一份数据
 * 在浏览器刷新甚至重启后仍可读取。仅用于需要在浏览器会话之间保留
 * 的"最近一次结果"等场景（例如六爻解卦结果页）。
 *
 * 读取优先级：localStorage → sessionStorage。
 * 写入策略：两边都写（保持向后兼容）。
 * 移除策略：两边都清。
 */

const PERSIST_KEY_PREFIX = 'taibu.persist.';

function toLocalKey(key: string): string {
  return `${PERSIST_KEY_PREFIX}${key}`;
}

export function readPersistentSessionJSON<T>(key: string): T | null {
  if (typeof window === 'undefined') return null;

  const localRaw = window.localStorage.getItem(toLocalKey(key));
  if (localRaw) {
    try {
      return JSON.parse(localRaw) as T;
    } catch {
      // fall through to sessionStorage
    }
  }

  const sessionRaw = window.sessionStorage.getItem(key);
  if (!sessionRaw) return null;
  try {
    return JSON.parse(sessionRaw) as T;
  } catch {
    return null;
  }
}

export function writePersistentSessionJSON<T>(key: string, value: T) {
  if (typeof window === 'undefined') return;
  const serialized = JSON.stringify(value);
  window.sessionStorage.setItem(key, serialized);
  try {
    window.localStorage.setItem(toLocalKey(key), serialized);
  } catch {
    // localStorage 可能因配额或隐私模式失败——降级为仅 sessionStorage 行为
  }
}

export function updatePersistentSessionJSON<T>(
  key: string,
  updater: (prev: T | null) => T,
) {
  const prev = readPersistentSessionJSON<T>(key);
  const next = updater(prev);
  writePersistentSessionJSON<T>(key, next);
}

export function removePersistentSessionJSON(key: string) {
  if (typeof window === 'undefined') return;
  window.sessionStorage.removeItem(key);
  window.localStorage.removeItem(toLocalKey(key));
}