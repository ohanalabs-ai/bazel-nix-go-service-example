// The smallest useful service: GET /healthz returns "ok" on :8080.
package main

import (
	"fmt"
	"log"
	"net/http"
)

func main() {
	http.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprintln(w, "ok")
	})
	log.Println("bazel-dockerfile listening on :8080")
	log.Fatal(http.ListenAndServe(":8080", nil))
}
