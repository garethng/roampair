package relay

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

func TestRelayForwardsBinaryFrame(t *testing.T) {
	hub := New("secret", slog.New(slog.NewTextHandler(io.Discard, nil)))
	mux := http.NewServeMux()
	mux.HandleFunc("/v1/relay", hub.Relay)
	server := httptest.NewServer(mux)
	defer server.Close()

	baseURL := "ws" + strings.TrimPrefix(server.URL, "http") + "/v1/relay?device=phone&role="
	mac := dial(t, baseURL+"mac")
	defer mac.CloseNow()
	ios := dial(t, baseURL+"ios")
	defer ios.CloseNow()

	payload := []byte{1, 2, 3, 4}
	if err := mac.Write(context.Background(), websocket.MessageBinary, payload); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	messageType, received, err := ios.Read(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if messageType != websocket.MessageBinary || string(received) != string(payload) {
		t.Fatalf("received type=%v payload=%v", messageType, received)
	}
}

func TestRelayForwardsMaximumPacketBatchFrame(t *testing.T) {
	hub := New("secret", slog.New(slog.NewTextHandler(io.Discard, nil)))
	server := httptest.NewServer(http.HandlerFunc(hub.Relay))
	defer server.Close()

	baseURL := "ws" + strings.TrimPrefix(server.URL, "http") + "?device=phone&role="
	mac := dial(t, baseURL+"mac")
	defer mac.CloseNow()
	ios := dial(t, baseURL+"ios")
	defer ios.CloseNow()

	payload := bytes.Repeat([]byte{0x5a}, 64*1024+8)
	if err := mac.Write(context.Background(), websocket.MessageBinary, payload); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	messageType, received, err := ios.Read(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if messageType != websocket.MessageBinary || !bytes.Equal(received, payload) {
		t.Fatalf("received type=%v bytes=%d", messageType, len(received))
	}
}

func TestRelayForwardsPacketBatchBurstInOrder(t *testing.T) {
	hub := New("secret", slog.New(slog.NewTextHandler(io.Discard, nil)))
	server := httptest.NewServer(http.HandlerFunc(hub.Relay))
	defer server.Close()

	baseURL := "ws" + strings.TrimPrefix(server.URL, "http") + "?device=phone&role="
	mac := dial(t, baseURL+"mac")
	defer mac.CloseNow()
	ios := dial(t, baseURL+"ios")
	defer ios.CloseNow()

	const frameCount = 256
	const payloadSize = 64*1024 + 8
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	received := make(chan error, 1)
	go func() {
		for sequence := 0; sequence < frameCount; sequence++ {
			messageType, payload, err := ios.Read(ctx)
			if err != nil {
				received <- err
				return
			}
			if messageType != websocket.MessageBinary || len(payload) != payloadSize {
				received <- errors.New("invalid relayed frame")
				return
			}
			if binary.BigEndian.Uint16(payload[2:4]) != uint16(sequence+1) {
				received <- errors.New("relayed frame sequence changed")
				return
			}
		}
		received <- nil
	}()

	payload := bytes.Repeat([]byte{0x5a}, payloadSize)
	for sequence := 0; sequence < frameCount; sequence++ {
		binary.BigEndian.PutUint16(payload[2:4], uint16(sequence+1))
		if err := mac.Write(ctx, websocket.MessageBinary, payload); err != nil {
			t.Fatal(err)
		}
	}
	if err := <-received; err != nil {
		t.Fatal(err)
	}
}

func TestRelayRejectsInvalidToken(t *testing.T) {
	hub := New("secret", slog.New(slog.NewTextHandler(io.Discard, nil)))
	server := httptest.NewServer(http.HandlerFunc(hub.Relay))
	defer server.Close()

	url := "ws" + strings.TrimPrefix(server.URL, "http") + "?device=phone&role=mac"
	_, response, err := websocket.Dial(context.Background(), url, nil)
	if err == nil {
		t.Fatal("expected handshake failure")
	}
	if response == nil || response.StatusCode != http.StatusUnauthorized {
		t.Fatalf("response=%v err=%v", response, err)
	}
}

func TestRelayAcceptsSameRoleReconnect(t *testing.T) {
	hub := New("secret", slog.New(slog.NewTextHandler(io.Discard, nil)))
	server := httptest.NewServer(http.HandlerFunc(hub.Relay))
	defer server.Close()

	url := "ws" + strings.TrimPrefix(server.URL, "http") + "?device=phone&role=ios"
	first := dial(t, url)
	defer first.CloseNow()
	second := dial(t, url)
	defer second.CloseNow()

	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	_, _, err := first.Read(ctx)
	if err == nil {
		t.Fatal("expected the displaced connection to close")
	}
}

func dial(t *testing.T, url string) *websocket.Conn {
	t.Helper()
	header := http.Header{}
	header.Set("Authorization", "Bearer secret")
	conn, response, err := websocket.Dial(context.Background(), url, &websocket.DialOptions{HTTPHeader: header})
	if err != nil {
		t.Fatalf("dial: response=%v err=%v", response, err)
	}
	conn.SetReadLimit(maxFrameBytes)
	return conn
}
