const fs = require('node:fs');
const path = require('node:path');

// Basic .env parser
function loadEnv() {
  const envPath = path.resolve(__dirname, '../.env');
  if (fs.existsSync(envPath)) {
    const content = fs.readFileSync(envPath, 'utf8');
    content.split('\n').forEach(line => {
      const match = line.match(/^([^=]+)=(.*)$/);
      if (match) {
        process.env[match[1]] = match[2];
      }
    });
  }
}

loadEnv();

async function test() {
  const apiKey = process.env.NEWAPI_API_KEY;
  const baseUrl = 'https://api.minimax.io/v1/chat/completions';
  
  console.log('Testing MiniMax API with key:', apiKey ? 'FOUND' : 'MISSING');
  if (apiKey) {
    console.log('Key snippet:', apiKey.substring(0, 10) + '...');
  }
  
  try {
    const res = await fetch(baseUrl, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${apiKey}`
      },
      body: JSON.stringify({
        model: 'MiniMax-M3',
        messages: [{ role: 'user', content: 'hi' }],
        max_tokens: 10
      })
    });
    
    console.log('Status:', res.status);
    const data = await res.json();
    console.log('Response:', JSON.stringify(data, null, 2));
  } catch (e) {
    console.error('Error:', e);
  }
}

test();
