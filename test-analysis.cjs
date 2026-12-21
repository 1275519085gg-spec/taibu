const fetch = (...args) => import('node-fetch').then(({default: fetch}) => fetch(...args));
async function run() {
  const res = await fetch('http://localhost:3000/api/bazi/analysis', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      chartId: '12345678-1234-1234-1234-123456789012',
      type: 'wuxing',
      modelId: 'MiniMax-Text-01'
    })
  });
  console.log(res.status, await res.text());
}
run();
