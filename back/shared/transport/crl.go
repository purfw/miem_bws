package transport

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"fmt"
	"os"
	"sync"
	"time"
)

// revocationList rejects peers whose certificate is listed in the CRL file. The
// file is read again when it changes, so a revocation needs no restart.
type revocationList struct {
	path   string
	issuer *x509.Certificate

	mu       sync.Mutex
	modified time.Time
	size     int64
	revoked  map[string]struct{}
}

func newRevocationList(path string, caPEM []byte) (*revocationList, error) {
	block, _ := pem.Decode(caPEM)
	if block == nil {
		return nil, errors.New("invalid mTLS CA")
	}
	issuer, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("parse mTLS CA: %w", err)
	}
	list := &revocationList{path: path, issuer: issuer}
	if _, err := list.serials(); err != nil {
		return nil, err
	}
	return list, nil
}

func (l *revocationList) serials() (map[string]struct{}, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	info, err := os.Stat(l.path)
	if err != nil {
		return nil, fmt.Errorf("mTLS CRL: %w", err)
	}
	if l.revoked != nil && info.ModTime().Equal(l.modified) && info.Size() == l.size {
		return l.revoked, nil
	}
	data, err := os.ReadFile(l.path)
	if err != nil {
		return nil, fmt.Errorf("read mTLS CRL: %w", err)
	}
	block, _ := pem.Decode(data)
	if block == nil || block.Type != "X509 CRL" {
		return nil, errors.New("invalid mTLS CRL")
	}
	crl, err := x509.ParseRevocationList(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("parse mTLS CRL: %w", err)
	}
	if err := crl.CheckSignatureFrom(l.issuer); err != nil {
		return nil, fmt.Errorf("verify mTLS CRL: %w", err)
	}
	revoked := make(map[string]struct{}, len(crl.RevokedCertificateEntries))
	for _, entry := range crl.RevokedCertificateEntries {
		revoked[entry.SerialNumber.String()] = struct{}{}
	}
	l.revoked, l.modified, l.size = revoked, info.ModTime(), info.Size()
	return revoked, nil
}

// verify runs after the standard chain checks on both sides of a connection. A
// CRL that cannot be read or verified refuses every peer.
func (l *revocationList) verify(state tls.ConnectionState) error {
	if len(state.PeerCertificates) == 0 {
		return errors.New("peer certificate is missing")
	}
	revoked, err := l.serials()
	if err != nil {
		return err
	}
	leaf := state.PeerCertificates[0]
	if _, found := revoked[leaf.SerialNumber.String()]; found {
		return fmt.Errorf("certificate %q is revoked", leaf.Subject.CommonName)
	}
	return nil
}
