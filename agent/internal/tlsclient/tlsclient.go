package tlsclient

import (
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"net/http"
	"os"
	"strings"
)

// Client returns an HTTP client that verifies servers against the system trust store, plus the PEM
// certificate(s) in caPath when one is given.
//
// caPath is how a user trusts the self-signed certificate of a brain that is not signed by a public
// CA. It is additive: on a LAN with a real certificate (Tailscale, mkcert, an internal CA) the empty
// path uses the OS roots and nothing needs configuring. Verification is never disabled.
func Client(caPath string) (*http.Client, error) {
	if strings.TrimSpace(caPath) == "" {
		return &http.Client{}, nil
	}

	raw, err := os.ReadFile(caPath)
	if err != nil {
		return nil, fmt.Errorf("read CA certificate %s: %w", caPath, err)
	}

	roots, err := x509.SystemCertPool()
	if err != nil || roots == nil {
		roots = x509.NewCertPool()
	}
	if !roots.AppendCertsFromPEM(raw) {
		return nil, fmt.Errorf("no PEM certificates found in %s", caPath)
	}

	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.TLSClientConfig = &tls.Config{
		RootCAs:    roots,
		MinVersion: tls.VersionTLS12,
	}
	return &http.Client{Transport: transport}, nil
}
