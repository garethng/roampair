package linkcore

import (
	"encoding/json"
	"log/slog"
	"net"
	"strconv"
	"sync"
	"time"
)

const installStatusPort = 51889

type InstallStatus struct {
	Stage            string `json:"stage"`
	Percent          int    `json:"percent"`
	Status           string `json:"status"`
	DisplayName      string `json:"display_name"`
	PackageName      string `json:"package_name"`
	BundleIdentifier string `json:"bundle_identifier"`
	ShortVersion     string `json:"short_version"`
	BuildVersion     string `json:"build_version"`
	UpdatedAt        string `json:"updated_at"`
}

func (status InstallStatus) withProgress(stage string, percent int, message string) InstallStatus {
	status.Stage = stage
	status.Percent = percent
	status.Status = message
	status.UpdatedAt = time.Now().UTC().Format(time.RFC3339Nano)
	return status
}

func installStage(status string) string {
	if len(status) >= len("Uploading") && status[:len("Uploading")] == "Uploading" {
		return "uploading"
	}
	if status == "Verifying installed app" {
		return "verifying"
	}
	return "installing"
}

func newJSONPublisher[T any](target string, port int, label string) func(T) {
	var mu sync.Mutex
	var connection net.Conn
	return func(value T) {
		data, err := json.Marshal(value)
		if err != nil {
			slog.Warn("could not encode "+label, "error", err)
			return
		}
		mu.Lock()
		defer mu.Unlock()
		if connection == nil {
			dialer := net.Dialer{Timeout: time.Second}
			connection, err = dialer.Dial(
				"udp6",
				net.JoinHostPort(target, strconv.Itoa(port)),
			)
			if err != nil {
				slog.Warn("could not open "+label+" channel", "error", err)
				return
			}
		}
		if _, err := connection.Write(data); err != nil {
			slog.Warn("could not publish "+label, "error", err)
			_ = connection.Close()
			connection = nil
		}
	}
}

func newInstallStatusPublisher(target string) func(InstallStatus) {
	return newJSONPublisher[InstallStatus](target, installStatusPort, "install status")
}

func newBridgeStatusPublisher(target string) func(BridgeStatus) {
	return newJSONPublisher[BridgeStatus](target, bridgeStatusPort, "bridge status")
}
