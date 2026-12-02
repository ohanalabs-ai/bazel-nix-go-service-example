// The smallest useful service: GET /healthz returns "ok" on :8080 (Node.js built-ins only).
const http = require("node:http");

http
  .createServer((req, res) => {
    if (req.url !== "/healthz") {
      res.writeHead(404).end();
      return;
    }
    res.writeHead(200, { "Content-Type": "text/plain" }).end("ok\n");
  })
  .listen(8080, () => console.log("js_binary listening on :8080"));
