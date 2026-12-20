package config

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestNormalizeDNSTTUDP(t *testing.T) {
	for raw, want := range map[string]string{
		"": ":53", "53": ":53", " 5300 ": ":5300", ":53": ":53",
		"0.0.0.0:5300": "0.0.0.0:5300", "127.0.0.1:53": "127.0.0.1:53",
		"[::]:53": "[::]:53", "[::1]:5300": "[::1]:5300", "65535": ":65535",
	} {
		t.Run(raw, func(t *testing.T) {
			got, err := NormalizeDNSTTUDP(raw)
			if err != nil || got != want {
				t.Fatalf("NormalizeDNSTTUDP(%q) = %q, %v; esperado %q", raw, got, err, want)
			}
		})
	}
	for _, raw := range []string{"0", "65536", "-1", "dns", "53:ssl", "127.0.0.1", "::1:53", "host:", "bad host:53", "http://host:53"} {
		if _, err := NormalizeDNSTTUDP(raw); err == nil {
			t.Errorf("aceitou endereço inválido %q", raw)
		}
	}
}

func TestManagerMigratesAndSavesDNSTTUDP(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.json")
	cfg := NewDefaultConfig("token-test")
	cfg.LogFile = filepath.Join(t.TempDir(), "proxy.log")
	cfg.DNSTT.Enable, cfg.DNSTT.Domain, cfg.DNSTT.UDP = true, "j.example", "53"
	cfg.DNSTT.PrivkeyFile = "/etc/dnstt/existing.key"
	data, _ := json.Marshal(cfg)
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	manager := NewManager(path)
	loaded, err := manager.Load()
	if err != nil {
		t.Fatal(err)
	}
	if loaded.DNSTT.UDP != ":53" || loaded.DNSTT.Domain != cfg.DNSTT.Domain || loaded.DNSTT.PrivkeyFile != cfg.DNSTT.PrivkeyFile || !loaded.DNSTT.Enable {
		t.Fatalf("migração incorreta: %+v", loaded.DNSTT)
	}
	data, err = os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var persisted Config
	if err := json.Unmarshal(data, &persisted); err != nil || persisted.DNSTT.UDP != ":53" {
		t.Fatalf("migração não persistida: %v", err)
	}
	loaded.DNSTT.UDP = "5300"
	if err := manager.Save(loaded); err != nil || loaded.DNSTT.UDP != ":5300" {
		t.Fatalf("Save não normalizou: %v", err)
	}
	before, _ := os.ReadFile(path)
	loaded.DNSTT.UDP = "65536"
	if err := manager.Save(loaded); err == nil {
		t.Fatal("Save aceitou porta inválida")
	}
	after, _ := os.ReadFile(path)
	if string(before) != string(after) {
		t.Fatal("Save inválido alterou arquivo")
	}
}
