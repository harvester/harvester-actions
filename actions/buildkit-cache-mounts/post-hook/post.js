// Runs at job end, before actions/cache's post step saves `path`.
// Extracts the BuildKit cache mounts into `path` with the shared script.
// A failure only warns: losing a cache update must not fail the build.
'use strict';

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const encoded = process.env['STATE_config'];
if (!encoded) {
  console.log('::warning::buildkit-cache-mounts: no saved state, skipping cache mount extraction');
  process.exit(0);
}
const state = JSON.parse(Buffer.from(encoded, 'base64').toString('utf8'));

if (state.skip === 'true') {
  console.log('Exact cache hit: skipping cache mount extraction.');
  process.exit(0);
}

const script = path.join(__dirname, '..', '..', '..', 'scripts', 'buildkit-cache-mounts.sh');
const result = spawnSync('bash', [script, 'extract'], {
  stdio: 'inherit',
  env: {
    ...process.env,
    MOUNTS: state.mounts,
    CACHE_PATH: state.path,
    BUILDER: state.builder,
    HELPER_IMAGE: state.helperImage,
  },
});

if (result.status !== 0) {
  console.log(`::warning::buildkit-cache-mounts: extracting cache mounts failed (exit ${result.status}); the cache will not be updated`);
  // Remove partial output so actions/cache has nothing to save.
  try {
    spawnSync('chmod', ['-R', 'u+w', state.path]);
    fs.rmSync(state.path, { recursive: true, force: true });
  } catch (err) {
    console.log(`::warning::buildkit-cache-mounts: cleaning ${state.path} failed: ${err.message}`);
  }
}
