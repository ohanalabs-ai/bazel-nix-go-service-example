// The smallest useful service: GET /healthz returns "ok" on :8080 (POSIX sockets + the C++ standard library).
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cstdio>
#include <cstring>
#include <string>

int main() {
  int srv = socket(AF_INET, SOCK_STREAM, 0);
  int one = 1;
  setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_ANY);
  addr.sin_port = htons(8080);
  if (bind(srv, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0 || listen(srv, 16) != 0) {
    std::perror("bind/listen");
    return 1;
  }
  std::puts("cc_binary listening on :8080");
  std::fflush(stdout);
  for (;;) {
    int c = accept(srv, nullptr, nullptr);
    if (c < 0) continue;
    char buf[1024];
    ssize_t n = read(c, buf, sizeof(buf) - 1);
    std::string req(buf, n > 0 ? static_cast<size_t>(n) : 0);
    std::string resp = req.rfind("GET /healthz ", 0) == 0
        ? "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 3\r\nConnection: close\r\n\r\nok\n"
        : "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    write(c, resp.data(), resp.size());
    close(c);
  }
}
