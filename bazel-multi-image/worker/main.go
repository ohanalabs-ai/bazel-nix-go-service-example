// worker: GET /healthz returns "ok worker" on :8080.
package main

import (
	"fmt"
	"log"
	"net/http"
)

func main() {
	http.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprintln(w, "ok worker")
	})
	log.Println("worker listening on :8080")
	log.Fatal(http.ListenAndServe(":8080", nil))
}
