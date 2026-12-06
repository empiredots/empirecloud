package mail

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestApplySNIWritesMailWebmailNginx(t *testing.T) {
	e := newSNIEnv(t)
	e.cfg.NginxMailDir = filepath.Join(e.base, "nginx-mail")
	e.cfg.InstallDir = "/usr/local/empirehost/current"
	e.cfg.LogDir = "/var/log/empirehost"
	e.cfg.IPv6File = filepath.Join(e.base, "no-ipv6")

	if err := os.WriteFile(e.cfg.IPv6File, nil, 0o644); err != nil {
		t.Fatal(err)
	}

	e.manager = New(e.cfg)

	certificate := e.pemFiles("mail.example.com")

	if err := e.manager.ApplySNI(context.Background(), []string{"example.com"}, []SNICertificate{certificate}); err != nil {
		t.Fatal(err)
	}

	nginx := e.read(filepath.Join(e.cfg.NginxMailDir, "mail.example.com.conf"))
	if !strings.Contains(nginx, "server_name mail.example.com;") ||
		!strings.Contains(nginx, "ssl_certificate "+certificate.CertificateFile+";") ||
		!strings.Contains(nginx, "fastcgi_pass unix:/run/php/empirehost-webmail.sock;") ||
		strings.Contains(nginx, "[::]:443") {
		t.Fatalf("nginx:\n%s", nginx)
	}

	if !strings.Contains(strings.Join(e.calls, "\n"), "nginx -t") ||
		!strings.Contains(strings.Join(e.calls, "\n"), "systemctl reload nginx") {
		t.Fatalf("calls = %q", e.calls)
	}
}
