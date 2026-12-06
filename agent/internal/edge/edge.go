// Package edge is the OpenResty daemon used as the public HTTP/TLS front.
package edge

const (
	Binary     = "/usr/bin/openresty"
	Unit       = "openresty"
	ConfigRoot = "/etc/openresty"
	WorkerUser = "empirehost-openresty"
)

func TestCommand() []string {
	return []string{Binary, "-t"}
}

func ReloadCommand() []string {
	return []string{"/usr/bin/systemctl", "reload", Unit}
}
