package proxy

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

// GetAuthenticatedUsersTotal counts each named account in the live tracker once,
// regardless of its number of transports, forwardings or Xray streams.
// A failed query is unavailable data, not an empty online list.
func GetAuthenticatedUsersTotal() (int, error) {
	dir := "/run"
	if runtime.GOOS == "windows" {
		dir = os.TempDir()
	} else if _, err := os.Stat(dir); err != nil {
		dir = "/tmp"
	}
	return queryAuthenticatedUsers(filepath.Join(dir, "proxy.sock"), time.Second)
}

func queryAuthenticatedUsers(socketPath string, timeout time.Duration) (int, error) {
	deadline := time.Now().Add(timeout)
	conn, err := net.DialTimeout("unix", socketPath, timeout)
	if err != nil {
		return 0, fmt.Errorf("query online accounts: %w", err)
	}
	defer conn.Close()
	if err := conn.SetDeadline(deadline); err != nil {
		return 0, err
	}
	if _, err := io.WriteString(conn, "GET_SUMMARY\n"); err != nil {
		return 0, err
	}
	var summary struct {
		Users map[string]int `json:"users"`
	}
	// Details are not retained: only the live account map is needed here.
	if err := json.NewDecoder(io.LimitReader(conn, 8<<20)).Decode(&summary); err != nil {
		return 0, fmt.Errorf("read online accounts: %w", err)
	}
	if summary.Users == nil {
		return 0, errors.New("online account map unavailable")
	}
	accounts := make(map[string]struct{}, len(summary.Users))
	for name, sessions := range summary.Users {
		if sessions < 0 {
			return 0, errors.New("invalid online session count")
		}
		name = strings.TrimSpace(name)
		if sessions > 0 && name != "" && name != "anonymous" {
			accounts[name] = struct{}{}
		}
	}
	return len(accounts), nil
}
