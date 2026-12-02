// Record the inputs for post.js. Nothing else happens until job end.
'use strict';

const fs = require('fs');

const state = {
  mounts: process.env['INPUT_MOUNTS'] || '',
  path: process.env['INPUT_PATH'] || '',
  builder: process.env['INPUT_BUILDER'] || '',
  helperImage: process.env['INPUT_HELPER-IMAGE'] || '',
  skip: process.env['INPUT_SKIP'] || 'false',
};

const encoded = Buffer.from(JSON.stringify(state)).toString('base64');
fs.appendFileSync(process.env['GITHUB_STATE'], `config=${encoded}\n`);

if (state.skip === 'true') {
  console.log('Exact cache hit: cache mounts will not be extracted at job end.');
} else {
  console.log('Cache mounts will be extracted at job end, then saved by actions/cache.');
}
