package relay

import (
	"context"
	"encoding/binary"
	"log/slog"
	"net/http"
	"sync"
	"time"

	"github.com/coder/websocket"
)

const (
	maxFrameBytes        = 4 << 20
	forwardWriteTimeout  = 60 * time.Second
	slowForwardThreshold = 2 * time.Second
)

type role string

const (
	roleMac role = "mac"
	roleIOS role = "ios"
)

type peer struct {
	conn            *websocket.Conn
	role            role
	forwardedBytes  uint64
	forwardedFrames uint64
}

type session struct {
	mac *peer
	ios *peer
}

type Hub struct {
	token    string
	logger   *slog.Logger
	mu       sync.Mutex
	sessions map[string]*session
}

func New(token string, logger *slog.Logger) *Hub {
	return &Hub{token: token, logger: logger, sessions: make(map[string]*session)}
}

func (h *Hub) Health(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte(`{"ok":true}`))
}

func (h *Hub) Relay(w http.ResponseWriter, r *http.Request) {
	if h.token == "" || r.Header.Get("Authorization") != "Bearer "+h.token {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}

	device := r.URL.Query().Get("device")
	requestedRole := role(r.URL.Query().Get("role"))
	if device == "" || (requestedRole != roleMac && requestedRole != roleIOS) {
		http.Error(w, "device and role=mac|ios are required", http.StatusBadRequest)
		return
	}

	conn, err := websocket.Accept(w, r, &websocket.AcceptOptions{
		OriginPatterns: []string{"*"},
	})
	if err != nil {
		return
	}
	conn.SetReadLimit(maxFrameBytes)
	p := &peer{conn: conn, role: requestedRole}
	displaced := h.attach(device, p)
	if displaced != nil {
		_ = displaced.conn.Close(websocket.StatusPolicyViolation, "replaced by reconnect")
	}

	h.logger.Info("peer connected", "device", device, "role", requestedRole)
	defer func() {
		h.detach(device, p)
		_ = conn.Close(websocket.StatusNormalClosure, "closed")
		h.logger.Info("peer disconnected", "device", device, "role", requestedRole)
	}()

	for {
		messageType, payload, err := conn.Read(r.Context())
		if err != nil {
			return
		}
		if messageType != websocket.MessageBinary {
			_ = conn.Close(websocket.StatusUnsupportedData, "binary frames required")
			return
		}
		target := h.counterpart(device, requestedRole)
		if target == nil {
			continue
		}
		started := time.Now()
		writeContext, cancel := context.WithTimeout(r.Context(), forwardWriteTimeout)
		err = target.conn.Write(writeContext, websocket.MessageBinary, payload)
		cancel()
		elapsed := time.Since(started)
		p.forwardedFrames++
		p.forwardedBytes += uint64(len(payload))
		sequence := uint16(0)
		if len(payload) >= 4 {
			sequence = binary.BigEndian.Uint16(payload[2:4])
		}
		if err != nil {
			h.logger.Warn("forward failed; closing both peers",
				"device", device,
				"from", requestedRole,
				"to", target.role,
				"sequence", sequence,
				"bytes", len(payload),
				"elapsedMs", elapsed.Milliseconds(),
				"forwardedFrames", p.forwardedFrames,
				"forwardedBytes", p.forwardedBytes,
				"error", err,
			)
			_ = target.conn.Close(websocket.StatusInternalError, "relay forward failed")
			return
		}
		if elapsed >= slowForwardThreshold {
			h.logger.Warn("slow forward",
				"device", device,
				"from", requestedRole,
				"to", target.role,
				"sequence", sequence,
				"bytes", len(payload),
				"elapsedMs", elapsed.Milliseconds(),
				"forwardedFrames", p.forwardedFrames,
				"forwardedBytes", p.forwardedBytes,
			)
		}
	}
}

func (h *Hub) attach(device string, p *peer) *peer {
	h.mu.Lock()
	defer h.mu.Unlock()
	s := h.sessions[device]
	if s == nil {
		s = &session{}
		h.sessions[device] = s
	}
	var old *peer
	if p.role == roleMac {
		old, s.mac = s.mac, p
	} else {
		old, s.ios = s.ios, p
	}
	return old
}

func (h *Hub) detach(device string, p *peer) {
	h.mu.Lock()
	defer h.mu.Unlock()
	s := h.sessions[device]
	if s == nil {
		return
	}
	if p.role == roleMac && s.mac == p {
		s.mac = nil
	}
	if p.role == roleIOS && s.ios == p {
		s.ios = nil
	}
	if s.mac == nil && s.ios == nil {
		delete(h.sessions, device)
	}
}

func (h *Hub) counterpart(device string, source role) *peer {
	h.mu.Lock()
	defer h.mu.Unlock()
	s := h.sessions[device]
	if s == nil {
		return nil
	}
	if source == roleMac {
		return s.ios
	}
	return s.mac
}
