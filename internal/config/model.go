package config

import (
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
)

// PortEntry representa uma porta configurada, podendo conter :ssl
type PortEntry struct {
	Port int  `json:"port"`
	SSL  bool `json:"ssl"`
}

// String retorna a representação no formato "80" ou "443:ssl"
func (p PortEntry) String() string {
	if p.SSL {
		return fmt.Sprintf("%d:ssl", p.Port)
	}
	return strconv.Itoa(p.Port)
}

// ParsePortEntry converte uma string como "443:ssl", "80" ou número em PortEntry
func ParsePortEntry(raw string) (PortEntry, error) {
	raw = strings.TrimSpace(raw)
	isSSL := false
	if strings.HasSuffix(strings.ToLower(raw), ":ssl") {
		isSSL = true
		raw = raw[:len(raw)-4]
	}
	portNum, err := strconv.Atoi(raw)
	if err != nil || portNum <= 0 || portNum > 65535 {
		return PortEntry{}, fmt.Errorf("porta inválida: %s", raw)
	}
	return PortEntry{Port: portNum, SSL: isSSL}, nil
}

// PortList é uma lista flexível de portas que aceita strings ("80", "443:ssl"), inteiros (80) ou objetos
type PortList []string

// UnmarshalJSON suporta array heterogêneo de strings, inteiros ou objetos
func (pl *PortList) UnmarshalJSON(data []byte) error {
	var rawList []json.RawMessage
	if err := json.Unmarshal(data, &rawList); err != nil {
		return err
	}

	result := make([]string, 0, len(rawList))
	for _, raw := range rawList {
		var s string
		if err := json.Unmarshal(raw, &s); err == nil {
			result = append(result, strings.TrimSpace(s))
			continue
		}

		var num int
		if err := json.Unmarshal(raw, &num); err == nil {
			result = append(result, strconv.Itoa(num))
			continue
		}

		var obj struct {
			Port interface{} `json:"port"`
			SSL  bool        `json:"ssl"`
		}
		if err := json.Unmarshal(raw, &obj); err == nil {
			pStr := fmt.Sprintf("%v", obj.Port)
			if obj.SSL {
				pStr += ":ssl"
			}
			result = append(result, pStr)
			continue
		}
	}
	*pl = result
	return nil
}

// Config representa a estrutura principal do /etc/proxyvt/config.json
type Config struct {
	SSL              SSLConfig    `json:"ssl"`
	Token            string       `json:"token"`
	Ports            PortList     `json:"ports"`
	LogLevel         string       `json:"log_level"`
	LogFile          string       `json:"log_file"`
	BufferSize       int          `json:"buffer_size"`
	MaxConnections   int          `json:"max_connections"`
	IdleTimeout      int          `json:"idle_timeout"`
	WriteTimeout     int          `json:"write_timeout"`
	Cert             string       `json:"cert"`
	CertInternal     bool         `json:"cert_internal"`
	DisplayBanner    bool         `json:"display_banner"`
	Response         string       `json:"response"`
	Multistatus      bool         `json:"multistatus"`
	MultistatusPorts string       `json:"multistatus_ports"`
	Ulimit           int          `json:"ulimit"`
	SSH              SSHConfig    `json:"ssh"`
	BTUN             BTUNConfig   `json:"btun"`
	Limits           LimitsConfig `json:"limits"`
	XHTTP            XHTTPConfig  `json:"xhttp"`
	DNSTT            DNSTTConfig  `json:"dnstt"`
	Ztun             ZtunConfig   `json:"ztun"`
	HCR              HCRConfig    `json:"hcr"`
	Xray             XrayConfig   `json:"xray"`
	UDPGW            UDPGWConfig  `json:"udpgw"`
}

type SSLConfig struct {
	Domain    string `json:"domain"`
	StateDir  string `json:"state_dir,omitempty"`
	AutoRenew *bool  `json:"auto_renew,omitempty"`
}

func (c SSLConfig) RenewEnabled() bool { return c.AutoRenew == nil || *c.AutoRenew }

// ParseMultistatusPorts valida e normaliza uma lista CSV de portas dedicadas ao handshake Multistatus.
// Aceita vazio (ou "-", "off", "none") para desativar portas dedicadas.
func ParseMultistatusPorts(raw string) ([]int, string, error) {
	trimmed := strings.TrimSpace(raw)
	switch strings.ToLower(trimmed) {
	case "", "-", "off", "none":
		return nil, "", nil
	}

	parts := strings.Split(trimmed, ",")
	ports := make([]int, 0, len(parts))
	strs := make([]string, 0, len(parts))
	seen := make(map[int]bool, len(parts))

	for _, item := range parts {
		clean := strings.TrimSpace(item)
		if strings.HasSuffix(strings.ToLower(clean), ":ssl") {
			clean = strings.TrimSpace(clean[:len(clean)-4])
		}
		portNum, err := strconv.Atoi(clean)
		if err != nil || portNum < 1 || portNum > 65535 {
			return nil, "", fmt.Errorf("porta multistatus inválida: %q", item)
		}
		if !seen[portNum] {
			seen[portNum] = true
			ports = append(ports, portNum)
			strs = append(strs, strconv.Itoa(portNum))
		}
	}
	return ports, strings.Join(strs, ","), nil
}

// SSHConfig define parâmetros do servidor SSH interno/legado
type SSHConfig struct {
	Internal     bool   `json:"internal"`
	InternalPort int    `json:"internal_port"`
	Port         int    `json:"port"`
	Auth         string `json:"auth"`
	AuthFile     string `json:"auth_file"`
	AllowRoot    bool   `json:"allow_root"`
	Banner       string `json:"banner"`
	BannerEnable bool   `json:"banner_enable"`
	BannerFile   string `json:"banner_file"`
}

// BTUNConfig define parâmetros do servidor UDP / DT-Proto via interface TUN
type BTUNConfig struct {
	Enable   bool   `json:"enable"`
	Tun      string `json:"tun"`
	Subnet   string `json:"subnet"`
	Subnet6  string `json:"subnet6"`
	Auth     string `json:"auth"`
	AuthFile string `json:"auth_file"`
	UDPPort  int    `json:"udp_port"`
}

// LimitsConfig define o controle de limites por usuário e expiração
type LimitsConfig struct {
	Enable              bool   `json:"enable"`
	DefaultUserLimit    int    `json:"default_user_limit"`
	PasswdFile          string `json:"passwd_file"`
	ExpireCheckInterval string `json:"expire_check_interval"`
	// KillExpired is a one-shot CLI flag (--kill-expired), not the reaper switch.
	KillExpired bool `json:"kill_expired"`
}

// XHTTPConfig define configurações do transporte SplitHTTP (VOID)
type XHTTPConfig struct {
	Path  string `json:"path"`
	Grace int    `json:"grace"`
	Idle  int    `json:"idle"`
}

// DNSTTConfig define parâmetros do servidor DNS Tunneling integrado
type DNSTTConfig struct {
	Enable      bool   `json:"enable"`
	Domain      string `json:"domain"`
	UDP         string `json:"udp"`
	Privkey     string `json:"privkey"`
	PrivkeyFile string `json:"privkey_file"`
	Fallback    string `json:"fallback"`
	Upstream    string `json:"upstream"`
	MTU         int    `json:"mtu"`
	RecordTypes string `json:"record_types,omitempty"`
}

// ZtunConfig define o motor Ztun Binary (magic ZTM1 nas mesmas portas TCP do proxy)
type ZtunConfig struct {
	Enable   bool   `json:"enable"`
	Upstream string `json:"upstream"`
	Auth     string `json:"auth"`
	AuthFile string `json:"auth_file"`
	Idle     int    `json:"idle"`
}

const (
	DefaultHCRMaxSessions          = 128
	DefaultHCRMaxSourceSessions    = 128
	DefaultHCRMaxConnections       = 2048
	DefaultHCRPollTimeout          = 8
	DefaultHCRIdle                 = 120
	DefaultHCRMaxDownloadFrame     = 6144
	DefaultHCRMaxReplayBytes       = 8 * 1024 * 1024
	DefaultHCRSessionStatsInterval = 10
)

// HCRConfig define o motor HCR / HTTP Custom Relay (header 62 B, opcodes 1..6)
type HCRConfig struct {
	Enable               bool   `json:"enable"`
	Target               string `json:"target"`
	Transport            string `json:"transport"`
	TLSCert              string `json:"tls_cert"`
	TLSKey               string `json:"tls_key"`
	TLSInternal          bool   `json:"tls_internal"`
	MaxSessions          int    `json:"max_sessions"`
	MaxSourceSessions    int    `json:"max_source_sessions"`
	MaxConnections       int    `json:"max_connections"`
	PollTimeout          int    `json:"poll_timeout"`
	Idle                 int    `json:"idle"`
	MaxDownloadFrame     int    `json:"max_download_frame"`
	MaxReplayBytes       int    `json:"max_replay_bytes"`
	SessionStatsInterval int    `json:"session_stats_interval"`
}

// Normalize aplica defaults do bloco HCR.
func (h *HCRConfig) Normalize() {
	if strings.TrimSpace(h.Transport) == "" {
		h.Transport = "auto"
	}
	switch strings.ToLower(strings.TrimSpace(h.Transport)) {
	case "plain", "tls", "auto":
		h.Transport = strings.ToLower(strings.TrimSpace(h.Transport))
	default:
		h.Transport = "auto"
	}
	if h.MaxSessions <= 0 {
		h.MaxSessions = DefaultHCRMaxSessions
	}
	if h.MaxConnections <= 0 {
		h.MaxConnections = DefaultHCRMaxConnections
	}
	if h.PollTimeout <= 0 {
		h.PollTimeout = DefaultHCRPollTimeout
	}
	if h.Idle <= 0 {
		h.Idle = DefaultHCRIdle
	}
	if h.MaxDownloadFrame <= 0 {
		h.MaxDownloadFrame = DefaultHCRMaxDownloadFrame
	}
	if h.MaxReplayBytes <= 0 {
		h.MaxReplayBytes = DefaultHCRMaxReplayBytes
	}
	if h.SessionStatsInterval < 0 {
		h.SessionStatsInterval = 0
	}
}

// UDPGWConfig define o BadVPN udpgw embutido (intercept via SSH interno)
type UDPGWConfig struct {
	Internal bool `json:"internal"`
	PortMin  int  `json:"port_min"`
	PortMax  int  `json:"port_max"`
}

const (
	DefaultUDPGWPortMin = 7100
	DefaultUDPGWPortMax = 7900
)

// Normalize aplica defaults e corrige a faixa de portas do udpgw embutido.
func (u *UDPGWConfig) Normalize() {
	if u.PortMin <= 0 {
		u.PortMin = DefaultUDPGWPortMin
	}
	if u.PortMax <= 0 {
		u.PortMax = DefaultUDPGWPortMax
	}
	if u.PortMin > 65535 {
		u.PortMin = DefaultUDPGWPortMin
	}
	if u.PortMax > 65535 {
		u.PortMax = DefaultUDPGWPortMax
	}
	if u.PortMin > u.PortMax {
		u.PortMin, u.PortMax = u.PortMax, u.PortMin
	}
}

// PortRangeLabel retorna a faixa configurada (ex.: "7100-7900").
func (u UDPGWConfig) PortRangeLabel() string {
	u.Normalize()
	return fmt.Sprintf("%d-%d", u.PortMin, u.PortMax)
}

// NewDefaultConfig gera uma configuração com todos os valores padrão recomendados
func NewDefaultConfig(token string) *Config {
	return &Config{
		Token:            token,
		Ports:            PortList{"80", "443:ssl"},
		LogLevel:         "error",
		LogFile:          "/var/log/proxy/proxy.log",
		BufferSize:       32768,
		MaxConnections:   0,
		IdleTimeout:      0,
		WriteTimeout:     0,
		Cert:             "",
		CertInternal:     true,
		DisplayBanner:    true,
		Response:         "VeltrixProxy",
		Multistatus:      true,
		MultistatusPorts: "",
		Ulimit:           65536,
		SSH: SSHConfig{
			Internal:     true,
			InternalPort: 0,
			Port:         22,
			Auth:         "shadow",
			AuthFile:     "",
			AllowRoot:    true,
			Banner:       "SSH-2.0-OpenSSH_9.2p1 Debian-2+deb12u3",
			BannerEnable: true,
			BannerFile:   "/etc/bannerssh",
		},
		BTUN: BTUNConfig{
			Enable:   true,
			Tun:      "btun0",
			Subnet:   "10.77.0.0/16",
			Subnet6:  "fd77::/64",
			Auth:     "shadow",
			AuthFile: "/etc/btun/users",
			UDPPort:  0,
		},
		Limits: LimitsConfig{
			Enable:              true,
			DefaultUserLimit:    0,
			PasswdFile:          "/etc/passwd",
			ExpireCheckInterval: "1m",
			KillExpired:         false,
		},
		XHTTP: XHTTPConfig{
			Path:  "/ssh",
			Grace: 15,
			Idle:  60,
		},
		DNSTT: DNSTTConfig{
			Enable:      false,
			Domain:      "",
			UDP:         ":53",
			Privkey:     "",
			PrivkeyFile: "/etc/dnstt/server.key",
			Fallback:    "",
			Upstream:    "",
			MTU:         1232,
			RecordTypes: "auto",
		},
		Ztun: ZtunConfig{
			Enable:   true,
			Upstream: "",
			Auth:     "shadow",
			AuthFile: "",
			Idle:     180,
		},
		HCR: HCRConfig{
			Enable:               true,
			Target:               "",
			Transport:            "auto",
			TLSCert:              "",
			TLSKey:               "",
			TLSInternal:          true,
			MaxSessions:          DefaultHCRMaxSessions,
			MaxSourceSessions:    DefaultHCRMaxSourceSessions,
			MaxConnections:       DefaultHCRMaxConnections,
			PollTimeout:          DefaultHCRPollTimeout,
			Idle:                 DefaultHCRIdle,
			MaxDownloadFrame:     DefaultHCRMaxDownloadFrame,
			MaxReplayBytes:       DefaultHCRMaxReplayBytes,
			SessionStatsInterval: DefaultHCRSessionStatsInterval,
		},
		Xray: defaultXrayConfig(""),
		UDPGW: UDPGWConfig{
			Internal: true,
			PortMin:  DefaultUDPGWPortMin,
			PortMax:  DefaultUDPGWPortMax,
		},
	}
}
