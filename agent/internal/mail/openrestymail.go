package mail

import (
	"bytes"
	"context"
	"embed"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"text/template"

	"empirehost/agent/internal/edge"
	"empirehost/agent/internal/validate"
)

//go:embed templates/openresty-mail-webmail.conf.tmpl
var openrestyMailTemplateFile embed.FS

var openrestyMailTemplate = template.Must(template.ParseFS(openrestyMailTemplateFile, "templates/openresty-mail-webmail.conf.tmpl"))

const systemctlProgram = "/usr/bin/systemctl"

type openrestyMailData struct {
	ServerName string
	CertFile   string
	KeyFile    string
	InstallDir string
	LogDir     string
	LogName    string
	IPv6       bool
}

func (m *Manager) applyMailWebmailOpenresty(ctx context.Context, certificates []SNICertificate) error {
	if m.cfg.OpenrestyMailDir == "" {
		return nil
	}

	if err := os.MkdirAll(m.cfg.OpenrestyMailDir, 0o755); err != nil {
		return err
	}

	backups, err := m.backupOpenrestyMailConfigs()
	if err != nil {
		return err
	}

	keep := map[string]bool{}

	for _, certificate := range certificates {
		name := certificate.Name
		if !strings.HasPrefix(name, "mail.") {
			continue
		}

		domain := strings.TrimPrefix(name, "mail.")
		serverName := "webmail." + domain
		if err := validate.Domain(serverName); err != nil {
			return fmt.Errorf("webmail host for %s: %w", name, err)
		}

		filename := serverName + ".conf"
		path := filepath.Join(m.cfg.OpenrestyMailDir, filename)
		keep[filename] = true

		content, err := renderOpenrestyMail(openrestyMailData{
			ServerName: serverName,
			CertFile:   certificate.CertificateFile,
			KeyFile:    certificate.KeyFile,
			InstallDir: m.cfg.InstallDir,
			LogDir:     m.cfg.LogDir,
			LogName:    strings.ReplaceAll(name, ".", "_"),
			IPv6:       m.ipv6Enabled(),
		})
		if err != nil {
			_ = m.restoreOpenrestyMailConfigs(backups)

			return err
		}

		if err := m.writeFile(path, content, 0o644, -1); err != nil {
			_ = m.restoreOpenrestyMailConfigs(backups)

			return err
		}
	}

	entries, err := os.ReadDir(m.cfg.OpenrestyMailDir)
	if err != nil {
		_ = m.restoreOpenrestyMailConfigs(backups)

		return err
	}

	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".conf") || keep[entry.Name()] {
			continue
		}

		if err := os.Remove(filepath.Join(m.cfg.OpenrestyMailDir, entry.Name())); err != nil && !errors.Is(err, os.ErrNotExist) {
			_ = m.restoreOpenrestyMailConfigs(backups)

			return err
		}
	}

	test := edge.TestCommand()
	if _, err := m.cfg.Run(ctx, test[0], test[1:]...); err != nil {
		_ = m.restoreOpenrestyMailConfigs(backups)

		return fmt.Errorf("OpenResty refused the mail webmail configuration: %w", err)
	}

	reload := edge.ReloadCommand()
	if _, err := m.cfg.Run(ctx, reload[0], reload[1:]...); err != nil {
		return fmt.Errorf("reload OpenResty: %w", err)
	}

	return nil
}

func renderOpenrestyMail(data openrestyMailData) ([]byte, error) {
	var buffer bytes.Buffer

	if err := openrestyMailTemplate.Execute(&buffer, data); err != nil {
		return nil, err
	}

	return buffer.Bytes(), nil
}

func (m *Manager) ipv6Enabled() bool {
	if m.cfg.IPv6File == "" {
		return false
	}

	info, err := os.Stat(m.cfg.IPv6File)
	if err != nil {
		return false
	}

	return info.Size() > 0
}

func (m *Manager) backupOpenrestyMailConfigs() (map[string][]byte, error) {
	backups := map[string][]byte{}

	entries, err := os.ReadDir(m.cfg.OpenrestyMailDir)
	if errors.Is(err, os.ErrNotExist) {
		return backups, nil
	}

	if err != nil {
		return nil, err
	}

	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".conf") {
			continue
		}

		path := filepath.Join(m.cfg.OpenrestyMailDir, entry.Name())
		content, err := os.ReadFile(path)
		if err != nil {
			return nil, err
		}

		backups[path] = content
	}

	return backups, nil
}

func (m *Manager) restoreOpenrestyMailConfigs(backups map[string][]byte) error {
	entries, err := os.ReadDir(m.cfg.OpenrestyMailDir)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}

	present := map[string]bool{}

	for path, content := range backups {
		present[path] = true

		if err := m.writeFile(path, content, 0o644, -1); err != nil {
			return err
		}
	}

	if errors.Is(err, os.ErrNotExist) {
		return nil
	}

	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".conf") {
			continue
		}

		path := filepath.Join(m.cfg.OpenrestyMailDir, entry.Name())
		if present[path] {
			continue
		}

		if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}

	return nil
}
