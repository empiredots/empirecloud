package mail

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestApplySNIWritesMailWebmailOpenresty(t *testing.T) {
	e := newSNIEnv(t)
	e.cfg.OpenrestyMailDir = filepath.Join(e.base, "openresty-mail")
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

	conf := e.read(filepath.Join(e.cfg.OpenrestyMailDir, "webmail.example.com.conf"))
	if !strings.Contains(conf, "server_name webmail.example.com;") ||
		!strings.Contains(conf, "ssl_certificate "+certificate.CertificateFile+";") ||
		!strings.Contains(conf, "root /usr/local/empirehost/current/webmail;") ||
		!strings.Contains(conf, "fastcgi_pass unix:/run/php/empirehost-webmail.sock;") ||
		strings.Contains(conf, "/webmail/") ||
		strings.Contains(conf, "[::]:443") {
		t.Fatalf("conf:\n%s", conf)
	}

	if !strings.Contains(strings.Join(e.calls, "\n"), "openresty -t") ||
		!strings.Contains(strings.Join(e.calls, "\n"), "systemctl reload openresty") {
		t.Fatalf("calls = %q", e.calls)
	}
}
