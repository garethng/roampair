package netstack

import (
	"encoding/binary"
	"net"
	"testing"
	"time"
)

type testWriter struct{ packets chan []byte }

func (w *testWriter) WritePacket(packet []byte) { w.packets <- packet }

func TestNewEngineAcceptsRemotePairingHostname(t *testing.T) {
	engine, err := NewEngine(
		&testWriter{packets: make(chan []byte, 1)}, nil, "iphone.local.", 51888, 49879,
	)
	if err != nil {
		t.Fatalf("NewEngine() error = %v", err)
	}
	engine.Close()
}

func TestNewEngineStripsIPv4InterfaceZone(t *testing.T) {
	engine, err := NewEngine(
		&testWriter{packets: make(chan []byte, 1)}, nil, "10.4.4.40%en0", 51888, 49879,
	)
	if err != nil {
		t.Fatalf("NewEngine() error = %v", err)
	}
	defer engine.Close()
	if engine.backendHost != "10.4.4.40" {
		t.Fatalf("backendHost = %q, want 10.4.4.40", engine.backendHost)
	}
}

func TestEngineRejectsNonIPv6Packet(t *testing.T) {
	engine, err := NewEngine(
		&testWriter{packets: make(chan []byte, 1)},
		nil,
		"127.0.0.1",
		51888,
		49879,
	)
	if err != nil {
		t.Fatal(err)
	}
	defer engine.Close()
	if err := engine.InputPacket([]byte{0x45}); err == nil {
		t.Fatal("InputPacket accepted an IPv4 packet")
	}
}

func TestEngineForwardsTCPToMappedLoopbackPort(t *testing.T) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	backendPort := listener.Addr().(*net.TCPAddr).Port
	accepted := make(chan net.Conn, 1)
	go func() {
		connection, acceptErr := listener.Accept()
		if acceptErr == nil {
			accepted <- connection
		}
	}()

	writer := &testWriter{packets: make(chan []byte, 4)}
	engine, err := NewEngine(writer, nil, "127.0.0.1", 51888, backendPort)
	if err != nil {
		t.Fatal(err)
	}
	defer engine.Close()
	if err := engine.InputPacket(tcpSYNPacket(40000, 51888)); err != nil {
		t.Fatal(err)
	}

	select {
	case connection := <-accepted:
		defer connection.Close()
	case <-time.After(2 * time.Second):
		t.Fatal("netstack did not connect to the mapped loopback port")
	}
	select {
	case packet := <-writer.packets:
		if len(packet) < 60 {
			t.Fatalf("short response packet: %d bytes", len(packet))
		}
		if sourcePort := binary.BigEndian.Uint16(packet[40:42]); sourcePort != 51888 {
			t.Fatalf("source port = %d, want 51888", sourcePort)
		}
		if flags := packet[53]; flags&0x12 != 0x12 {
			t.Fatalf("TCP flags = %#x, want SYN-ACK", flags)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("netstack did not generate a SYN-ACK")
	}
}

func TestProxyCopiesBothDirections(t *testing.T) {
	leftClient, leftProxy := net.Pipe()
	rightProxy, rightClient := net.Pipe()
	done := make(chan struct{})
	go func() {
		proxy(leftProxy, rightProxy)
		close(done)
	}()

	go func() { _, _ = leftClient.Write([]byte("request")) }()
	buffer := make([]byte, 7)
	if _, err := rightClient.Read(buffer); err != nil || string(buffer) != "request" {
		t.Fatalf("left to right: data=%q error=%v", buffer, err)
	}
	go func() { _, _ = rightClient.Write([]byte("reply")) }()
	buffer = make([]byte, 5)
	if _, err := leftClient.Read(buffer); err != nil || string(buffer) != "reply" {
		t.Fatalf("right to left: data=%q error=%v", buffer, err)
	}
	_ = leftClient.Close()
	_ = rightClient.Close()
	<-done
}

func tcpSYNPacket(sourcePort, destinationPort uint16) []byte {
	packet := make([]byte, 60)
	packet[0] = 0x60
	binary.BigEndian.PutUint16(packet[4:6], 20)
	packet[6] = 6
	packet[7] = 64
	copy(packet[8:24], net.ParseIP("fd42:6462:7269::1").To16())
	copy(packet[24:40], net.ParseIP("fd42:6462:7269::2").To16())
	binary.BigEndian.PutUint16(packet[40:42], sourcePort)
	binary.BigEndian.PutUint16(packet[42:44], destinationPort)
	binary.BigEndian.PutUint32(packet[44:48], 1)
	packet[52] = 5 << 4
	packet[53] = 0x02
	binary.BigEndian.PutUint16(packet[54:56], 65535)
	binary.BigEndian.PutUint16(packet[56:58], tcpChecksum(packet))
	return packet
}

func tcpChecksum(packet []byte) uint16 {
	pseudoHeader := make([]byte, 40+len(packet)-40)
	copy(pseudoHeader[0:32], packet[8:40])
	binary.BigEndian.PutUint32(pseudoHeader[32:36], uint32(len(packet)-40))
	pseudoHeader[39] = 6
	copy(pseudoHeader[40:], packet[40:])
	var sum uint32
	for offset := 0; offset < len(pseudoHeader); offset += 2 {
		sum += uint32(binary.BigEndian.Uint16(pseudoHeader[offset : offset+2]))
	}
	for sum > 0xffff {
		sum = (sum & 0xffff) + (sum >> 16)
	}
	return ^uint16(sum)
}
