import { getModelsAsync } from './src/lib/server/ai-config.js';
import { getOrderedModelSources } from './src/lib/ai/source-runtime.js';
import dotenv from 'dotenv';

dotenv.config();

async function check() {
    try {
        const models = await getModelsAsync();
        console.log(`Found ${models.length} models.`);
        for (const m of models) {
            const sources = getOrderedModelSources(m);
            console.log(`Model: ${m.id} (${m.name}), Sources: ${sources.length}`);
            for (const s of sources) {
                console.log(`  - Source: ${s.sourceKey}, API URL: ${s.apiUrl}, Key Var: ${s.apiKeyEnvVar}, Has Key: ${!!process.env[s.apiKeyEnvVar]}`);
            }
        }
    } catch (e) {
        console.error(e);
    }
}

check();
