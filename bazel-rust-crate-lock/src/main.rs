//! GET /healthz returns `ok` on :$PORT (default 8080) (tiny_http, from //third_party:Cargo.bazel.lock).
use tiny_http::{Response, Server};

fn main() {
    let port = std::env::var("PORT").unwrap_or_else(|_| "8080".to_string());
    let server = Server::http(format!("0.0.0.0:{port}")).expect("bind");
    for request in server.incoming_requests() {
        let response = if request.url() == "/healthz" {
            Response::from_string("ok\n")
        } else {
            Response::from_string("not found\n").with_status_code(404)
        };
        let _ = request.respond(response);
    }
}
