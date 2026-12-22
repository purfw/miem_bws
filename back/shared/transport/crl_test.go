package transport

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"math/big"
	"os"
	"path/filepath"
	"testing"
	"time"
)

type testAuthority struct {
	cert *x509.Certificate
	key  *ecdsa.PrivateKey
	pem  []byte
}

func newTestAuthority(t *testing.T) testAuthority {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "Test CA"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour), IsCA: true,
		BasicConstraintsValid: true, KeyUsage: x509.KeyUsageCertSign | x509.KeyUsageCRLSign}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	return testAuthority{cert: cert, key: key, pem: pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})}
}

func (a testAuthority) writeCRL(t *testing.T, path string, number int64, serials ...int64) {
	t.Helper()
	list := &x509.RevocationList{Number: big.NewInt(number), ThisUpdate: time.Now().Add(-time.Minute), NextUpdate: time.Now().Add(time.Hour)}
	for _, serial := range serials {
		list.RevokedCertificateEntries = append(list.RevokedCertificateEntries,
			x509.RevocationListEntry{SerialNumber: big.NewInt(serial), RevocationTime: time.Now()})
	}
	der, err := x509.CreateRevocationList(rand.Reader, list, a.cert, a.key)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: "X509 CRL", Bytes: der}), 0o600); err != nil {
		t.Fatal(err)
	}
}

func peer(serial int64) tls.ConnectionState {
	return tls.ConnectionState{PeerCertificates: []*x509.Certificate{{SerialNumber: big.NewInt(serial)}}}
}

func TestRevokedPeerIsRefusedWithoutRestart(t *testing.T) {
	authority := newTestAuthority(t)
	path := filepath.Join(t.TempDir(), "crl.pem")
	authority.writeCRL(t, path, 1)
	list, err := newRevocationList(path, authority.pem)
	if err != nil {
		t.Fatal(err)
	}
	if err := list.verify(peer(7)); err != nil {
		t.Fatalf("valid certificate refused: %v", err)
	}
	authority.writeCRL(t, path, 2, 7)
	if err := list.verify(peer(7)); err == nil {
		t.Fatal("revoked certificate accepted")
	}
	if err := list.verify(peer(8)); err != nil {
		t.Fatalf("another certificate refused: %v", err)
	}
	if err := list.verify(tls.ConnectionState{}); err == nil {
		t.Fatal("missing peer certificate accepted")
	}
}

func TestUntrustedCRLIsRefused(t *testing.T) {
	authority, stranger := newTestAuthority(t), newTestAuthority(t)
	path := filepath.Join(t.TempDir(), "crl.pem")
	if _, err := newRevocationList(path, authority.pem); err == nil {
		t.Fatal("missing CRL accepted")
	}
	stranger.writeCRL(t, path, 1)
	if _, err := newRevocationList(path, authority.pem); err == nil {
		t.Fatal("CRL of another CA accepted")
	}
	if err := os.WriteFile(path, []byte("not a CRL"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := newRevocationList(path, authority.pem); err == nil {
		t.Fatal("malformed CRL accepted")
	}
}
