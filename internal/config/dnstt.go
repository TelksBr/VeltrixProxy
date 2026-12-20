package config

import (
	"fmt"
	"net"
	"strconv"
	"strings"
)

// NormalizeDNSTTUDP aceita uma porta isolada ou um endereço host:porta.
func NormalizeDNSTTUDP(raw string) (string, error) {
	addr := strings.TrimSpace(raw)
	if addr == "" {
		return ":53", nil
	}
	if !strings.Contains(addr, ":") {
		addr = ":" + addr
	}
	host, portString, err := net.SplitHostPort(addr)
	if err != nil {
		return "", fmt.Errorf("endereço UDP inválido: use :53 ou host:porta")
	}
	if portString == "" || strings.IndexFunc(portString, func(r rune) bool { return r < '0' || r > '9' }) >= 0 {
		return "", fmt.Errorf("porta UDP inválida: use um número entre 1 e 65535")
	}
	port, err := strconv.Atoi(portString)
	if err != nil || port < 1 || port > 65535 {
		return "", fmt.Errorf("porta UDP inválida: use um número entre 1 e 65535")
	}
	if strings.ContainsAny(host, " \t\r\n/\\") || (strings.Contains(host, ":") && net.ParseIP(strings.Split(host, "%")[0]) == nil) {
		return "", fmt.Errorf("host UDP inválido")
	}
	return net.JoinHostPort(host, strconv.Itoa(port)), nil
}
