package proxy

import (
	"bufio"
	"encoding/json"
	"io"
	"net"
	"os"
	"testing"
	"time"
)

func onlineTestSocket(t *testing.T, respond func(net.Conn, int)) string {
	t.Helper()
	f, err := os.CreateTemp("", "vt-online-*")
	if err != nil {
		t.Fatal(err)
	}
	path := f.Name()
	_ = f.Close()
	_ = os.Remove(path)
	listener, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close(); _ = os.Remove(path) })
	go func() {
		for i := 0; ; i++ {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			func() {
				defer conn.Close()
				_ = conn.SetDeadline(time.Now().Add(time.Second))
				command, err := bufio.NewReader(conn).ReadString('\n')
				if err != nil {
					return
				}
				if command != "GET_SUMMARY\n" {
					t.Errorf("unexpected IPC command %q", command)
					return
				}
				respond(conn, i)
			}()
		}
	}()
	return path
}

func TestAuthenticatedUsersStableAcrossStreamChurn(t *testing.T) {
	// Streams change from 2 to 10,240 without creating new accounts. Zero
	// means the last session actually ended and must be reflected immediately.
	counts := []int{2, 10240, 1, 0}
	path := onlineTestSocket(t, func(conn net.Conn, i int) {
		_ = json.NewEncoder(conn).Encode(map[string]any{
			"total": counts[i] + 1,
			"users": map[string]int{"alice": counts[i], "bob": 1, "anonymous": 19, "": 4},
		})
	})
	for i, want := range []int{2, 2, 2, 1} {
		got, err := queryAuthenticatedUsers(path, time.Second)
		if err != nil || got != want {
			t.Fatalf("sample %d: got %d, %v; want %d", i, got, err, want)
		}
	}
}

func TestAuthenticatedUsersUnavailableIsNotZero(t *testing.T) {
	responses := []string{
		`{"users":{"alice":1}}`,
		`{"total":0}`,
		`{"users":`,
		`{"users":{"alice":-1}}`,
		`{"users":{}}`,
	}
	path := onlineTestSocket(t, func(conn net.Conn, i int) { _, _ = io.WriteString(conn, responses[i]+"\n") })
	for i := range responses {
		count, err := queryAuthenticatedUsers(path, time.Second)
		if i == 0 && (count != 1 || err != nil) {
			t.Fatalf("initial online query: %d, %v", count, err)
		}
		if i > 0 && i < 4 && err == nil {
			t.Fatalf("sample %d silently reported %d users for unavailable/invalid data", i, count)
		}
		if i == 4 && (count != 0 || err != nil) {
			t.Fatalf("fresh zero must be reported immediately: %d, %v", count, err)
		}
	}
}

func TestAuthenticatedUsersReadTimeout(t *testing.T) {
	path := onlineTestSocket(t, func(conn net.Conn, _ int) {
		// Wait for the client's deadline to close its connection.
		_, _ = conn.Read(make([]byte, 1))
	})
	start := time.Now()
	if _, err := queryAuthenticatedUsers(path, 50*time.Millisecond); err == nil {
		t.Fatal("stalled tracker must not report zero")
	}
	if elapsed := time.Since(start); elapsed > time.Second {
		t.Fatalf("query blocked for %s", elapsed)
	}
}

// Opt-in, read-only interoperability check against an installed proxy daemon.
// No fixtures, authentication attempts, restarts or connection changes.
func TestAuthenticatedUsersLiveTracker(t *testing.T) {
	if os.Getenv("VTPROXY_TEST_LIVE_ONLINES") != "1" {
		t.Skip("live tracker check not requested")
	}
	count, err := GetAuthenticatedUsersTotal()
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("named authenticated accounts in live tracker: %d", count)
}
