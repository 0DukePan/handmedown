package link

import (
	"context"
	"encoding/pem"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/0DukePan/handmedown/agent/internal/tlsclient"
	"github.com/coder/websocket"
)

// A brain served over TLS is trusted only when its certificate is in the agent's trust store. This
// drives a real wss:// handshake against a test server and asserts the hello the brain receives.
func TestClientSpeaksWebSocketOverTLSWithACustomCA(t *testing.T) {
	helloSeen := make(chan Hello, 1)

	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		conn, err := websocket.Accept(w, r, nil)
		if err != nil {
			return
		}
		defer conn.CloseNow()

		kind, frame, err := conn.Read(r.Context())
		if err != nil || kind != websocket.MessageText {
			return
		}
		envelope, err := Decode(frame)
		if err != nil || envelope.Type != TypeHello {
			return
		}
		var hello Hello
		if err := Into(envelope, &hello); err != nil {
			return
		}
		helloSeen <- hello

		welcome, err := Encode(TypeWelcome, Welcome{NodeID: "n-1", BrainVersion: "test", BeatMS: 5000})
		if err == nil {
			_ = conn.Write(r.Context(), websocket.MessageText, welcome)
		}
		<-r.Context().Done()
	}))
	server.Config.ErrorLog = log.New(io.Discard, "", 0)
	server.StartTLS()
	defer server.Close()

	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})
	certPath := filepath.Join(t.TempDir(), "ca.pem")
	if err := os.WriteFile(certPath, certPEM, 0o644); err != nil {
		t.Fatalf("write test CA: %v", err)
	}

	httpClient, err := tlsclient.Client(certPath)
	if err != nil {
		t.Fatalf("tlsclient.Client: %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	client := &Client{
		URL:        strings.Replace(server.URL, "https://", "wss://", 1),
		Token:      "join-token",
		HTTPClient: httpClient,
		Facts: func() map[string]any {
			return map[string]any{
				"host": "pixel-test", "os": "linux", "arch": "arm64", "cores": 4,
				"mem_mb": 4096, "disk_free_mb": 8000, "battery": 80, "power": "battery", "thermal": "nominal",
				"agent_version": "test",
			}
		},
		Log: io.Discard,
		Run: func(context.Context, Lease, func(int, int)) (Done, error) {
			return Done{}, nil
		},
	}

	done := make(chan error, 1)
	go func() { done <- client.ConnectAndServe(ctx) }()

	select {
	case hello := <-helloSeen:
		if hello.Host != "pixel-test" || hello.Battery != 80 || hello.Power != "battery" || hello.Token != "join-token" {
			t.Errorf("hello = %+v, want the facts and token to arrive over TLS", hello)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the brain never received a hello over wss")
	}

	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("ConnectAndServe returned error after cancel: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("ConnectAndServe did not stop after cancel")
	}
}
