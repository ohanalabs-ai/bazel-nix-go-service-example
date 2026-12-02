'use strict';

// GET /healthz -> 200 "ok" on $PORT (default 8080).
const express = require('express');

function createApp() {
  const app = express();
  app.disable('x-powered-by');
  app.get('/healthz', (_req, res) => res.type('text/plain').send('ok'));
  return app;
}

if (require.main === module) {
  const port = Number(process.env.PORT || 8080);
  createApp().listen(port, () => process.stdout.write(`listening on :${port}\n`));
}

module.exports = { createApp };
