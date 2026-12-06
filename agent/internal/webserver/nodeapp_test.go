package webserver

import (
	"strings"
	"testing"
)

// A domain running a Node.js app is reverse-proxied straight to the app on its
// per-account unix socket, with the headers a WebSocket upgrade needs, and gets
// no PHP pool and no Apache vhost.
func TestApplyNodeAppProxiesToTheAppAndWritesNoApache(t *testing.T) {
	env := newEnv(t)

	site := budiSite
	site.NodeApp = true

	if _, err := env.apply(site); err != nil {
		t.Fatalf("apply failed: %v", err)
	}

	vhost := env.read(env.openrestyVhost("budi", "example.com"))

	assertContains(t, "openresty vhost", vhost,
		"server_name example.com www.example.com;",
		"location / {\n        proxy_pass http://unix:/run/empirehost-nodeapp/budi/example.com.sock:;",
		"proxy_http_version 1.1;",
		"proxy_set_header Upgrade $http_upgrade;",
		"proxy_set_header Connection $connection_upgrade;",
		"location ~ /\\.(?!well-known(?:/|$)) {",
		"include "+env.cfg.OpenrestyDir+"/budi/suspended*.inc;",
	)

	// It is not served by Apache/PHP: no proxy to Apache and no PHP handler.
	assertNotContains(t, "openresty vhost", vhost,
		"empirehost_apache_tls", "127.0.0.1:8080", "@apache", "fastcgi", "root /home", "<no value>",
	)

	if open, close := strings.Count(vhost, "{"), strings.Count(vhost, "}"); open != close {
		t.Fatalf("unbalanced braces (%d/%d):\n%s", open, close, vhost)
	}

	// No Apache vhost and no PHP-FPM pool for a Node.js app.
	env.assertMissing(env.apacheVhost("budi", "example.com"))
	env.assertMissing(env.poolFile("budi", "8.4"))
}

// Over HTTPS the domain's app is reached the same way: OpenResty terminates TLS and
// proxies to the app on its unix socket (there is no Apache-over-TLS upstream).
func TestApplyNodeAppOverHTTPSStillProxiesToTheApp(t *testing.T) {
	env := newEnv(t)
	env.writeCertificate("example.com", "example.com")

	site := budiSite
	site.NodeApp = true
	site.SSL = true

	if _, err := env.apply(site); err != nil {
		t.Fatalf("apply failed: %v", err)
	}

	vhost := env.read(env.openrestyVhost("budi", "example.com"))

	if strings.Count(vhost, "proxy_pass http://unix:/run/empirehost-nodeapp/budi/example.com.sock:;") != 2 {
		t.Fatalf("both the HTTP and HTTPS servers should proxy to the app:\n%s", vhost)
	}

	assertContains(t, "openresty vhost", vhost, "listen 443 ssl http2;")
	assertNotContains(t, "openresty vhost", vhost, "empirehost_apache_tls")
}

// An alias of a domain that runs a Node.js app shows that domain's website, so
// it proxies to the parent's app socket: the alias has no app (and so no
// socket) of its own.
func TestApplyNodeAppAliasProxiesToTheAppOfItsParent(t *testing.T) {
	env := newEnv(t)

	alias := budiSite
	alias.Domain = "example.net"
	alias.Kind = KindAlias
	alias.Parent = "example.com"
	alias.NodeApp = true

	if _, err := env.apply(alias); err != nil {
		t.Fatalf("apply failed: %v", err)
	}

	vhost := env.read(env.openrestyVhost("budi", "example.net"))

	assertContains(t, "openresty vhost", vhost,
		"server_name example.net www.example.net;",
		"location / {\n        proxy_pass http://unix:/run/empirehost-nodeapp/budi/example.com.sock:;",
	)
	assertNotContains(t, "openresty vhost", vhost, "example.net.sock")
}
