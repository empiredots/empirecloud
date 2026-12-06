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
)

//go:embed templates/nginx-mail-webmail.conf.tmpl
var nginxMailTemplateFile embed.FS

var nginxMailTemplate = template.Must(template.ParseFS(nginxMailTemplateFile, "templates/nginx-mail-webmail.conf.tmpl"))

const (
	nginxProgram      = "/usr/sbin/nginx"
	systemctlProgram  = "/usr/bin/systemctl"
)

type nginxMailData struct {
	ServerName string
	CertFile   string
	KeyFile    string
	InstallDir string
	LogDir     string
	LogName    string
	IPv6       bool
}

func (m *Manager) applyMailWebmailNginx(ctx context.Context, certificates []SNICertificate) error {
	if m.cfg.NginxMailDir == "" {
		return nil
	}

	if err := os.MkdirAll(m.cfg.NginxMailDir, 0o755); err != nil {
		return err
	}

	backups, err := m.backupNginxMailConfigs()
	if err != nil {
		return err
	}

	keep := map[string]bool{}

	for _, certificate := range certificates {
		name := certificate.Name
		if !strings.HasPrefix(name, "mail.") {
			continue
		}

		filename := name + ".conf"
		path := filepath.Join(m.cfg.NginxMailDir, filename)
		keep[filename] = true

		content, err := renderNginxMail(nginxMailData{
			ServerName: name,
			CertFile:   certificate.CertificateFile,
			KeyFile:    certificate.KeyFile,
			InstallDir: m.cfg.InstallDir,
			LogDir:     m.cfg.LogDir,
			LogName:    strings.ReplaceAll(name, ".", "_"),
			IPv6:       m.ipv6Enabled(),
		})
		if err != nil {
			_ = m.restoreNginxMailConfigs(backups)

			return err
		}

		if err := m.writeFile(path, content, 0o644, -1); err != nil {
			_ = m.restoreNginxMailConfigs(backups)

			return err
		}
	}

	entries, err := os.ReadDir(m.cfg.NginxMailDir)
	if err != nil {
		_ = m.restoreNginxMailConfigs(backups)

		return err
	}

	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".conf") || keep[entry.Name()] {
			continue
		}

		if err := os.Remove(filepath.Join(m.cfg.NginxMailDir, entry.Name())); err != nil && !errors.Is(err, os.ErrNotExist) {
			_ = m.restoreNginxMailConfigs(backups)

			return err
		}
	}

	if _, err := m.cfg.Run(ctx, nginxProgram, "-t"); err != nil {
		_ = m.restoreNginxMailConfigs(backups)

		return fmt.Errorf("Nginx refused the mail webmail configuration: %w", err)
	}

	if _, err := m.cfg.Run(ctx, systemctlProgram, "reload", "nginx"); err != nil {
		return fmt.Errorf("reload Nginx: %w", err)
	}

	return nil
}

func renderNginxMail(data nginxMailData) ([]byte, error) {
	var buffer bytes.Buffer

	if err := nginxMailTemplate.Execute(&buffer, data); err != nil {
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

func (m *Manager) backupNginxMailConfigs() (map[string][]byte, error) {
	backups := map[string][]byte{}

	entries, err := os.ReadDir(m.cfg.NginxMailDir)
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

		path := filepath.Join(m.cfg.NginxMailDir, entry.Name())
		content, err := os.ReadFile(path)
		if err != nil {
			return nil, err
		}

		backups[path] = content
	}

	return backups, nil
}

func (m *Manager) restoreNginxMailConfigs(backups map[string][]byte) error {
	entries, err := os.ReadDir(m.cfg.NginxMailDir)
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

		path := filepath.Join(m.cfg.NginxMailDir, entry.Name())
		if present[path] {
			continue
		}

		if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}

	return nil
}