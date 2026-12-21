const { clearModelCache } = require('../src/lib/server/ai-config');

try {
    clearModelCache();
    console.log('Cache cleared successfully.');
} catch (e) {
    console.error('Failed to clear cache:', e);
}
