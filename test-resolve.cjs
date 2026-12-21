async function run() {
  const { resolveModelAccessAsync } = await import('./src/lib/ai/ai-access.ts');
  const res = await resolveModelAccessAsync('', '', 'free', false, { requireVision: false });
  console.log(res);
}
run();
