package tlsclient

import (
	"encoding/pem"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func startTLSServer(t *testing.T) *httptest.Server {
	t.Helper()

	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, "ok")
	}))
	server.Config.ErrorLog = log.New(io.Discard, "", 0)
	server.StartTLS()
	t.Cleanup(server.Close)
	return server
}

func writeServerCert(t *testing.T, server *httptest.Server) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "ca.pem")
	encoded := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})
	if err := os.WriteFile(path, encoded, 0o644); err != nil {
		t.Fatalf("write cert: %v", err)
	}
	return path
}

func TestClientTrustsTheCertificateItIsGiven(t *testing.T) {
	server := startTLSServer(t)
	client, err := Client(writeServerCert(t, server))
	if err != nil {
		t.Fatalf("Client: %v", err)
	}

	response, err := client.Get(server.URL)
	if err != nil {
		t.Fatalf("GET with trusted CA: %v", err)
	}
	defer response.Body.Close()

	if response.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, want 200", response.StatusCode)
	}
}

func TestClientDoesNotDisableVerification(t *testing.T) {
	server := startTLSServer(t)
	client, err := Client("")
	if err != nil {
		t.Fatalf("Client: %v", err)
	}

	// httptest's certificate is self-signed, so the system pool must reject it. If this ever passes,
	// verification was turned off somewhere.
	if _, err := client.Get(server.URL); err == nil {
		t.Fatal("GET without the CA succeeded: certificate verification was disabled")
	}
}

func TestClientRejectsBadCAFiles(t *testing.T) {
	if _, err := Client(filepath.Join(t.TempDir(), "missing.pem")); err == nil {
		t.Fatal("Client accepted a missing CA file")
	}

	junk := filepath.Join(t.TempDir(), "junk.pem")
	if err := os.WriteFile(junk, []byte("not a certificate"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := Client(junk); err == nil {
		t.Fatal("Client accepted a file with no PEM certificates")
	}
}
