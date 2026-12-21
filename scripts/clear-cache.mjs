import { clearModelCache } from './src/lib/server/ai-config.js';
import dotenv from 'dotenv';

dotenv.config();

try {
    clearModelCache();
    console.log('Cache cleared successfully.');
} catch (e) {
    console.error('Failed to clear cache:', e);
}
