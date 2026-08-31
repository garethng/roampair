package linkcore

import (
	"context"
	"net"
	"net/netip"
	"os/exec"
	"runtime"
	"strconv"
	"strings"
)

const ModuleVersion = "0.1.0"
const PinnedLinkCoreCommit = "3ebc297691a9e364772aef027744ebc0c49421a5"

type DoctorReport struct {
	MacOS                bool   `json:"macos"`
	Arm64                bool   `json:"arm64"`
	BuildMetadataValid   bool   `json:"build_metadata_valid"`
	BuildVersion         string `json:"build_version"`
	LinkCoreCommit       string `json:"link_core_commit"`
	PatchSHA256          string `json:"patch_sha256"`
	ProfileValid         bool   `json:"profile_valid"`
	PairRecordValid      bool   `json:"pair_record_valid"`
	BridgeInterfaceReady bool   `json:"bridge_interface_ready"`
	BridgeReachable      bool   `json:"bridge_reachable"`
	RemoteListenerOpen   bool   `json:"remote_listener_open"`
	RemoteListenerStatus string `json:"remote_listener_status"`
}

type BuildMetadata struct {
	Version        string
	LinkCoreCommit string
	PatchSHA256    string
}

func validateBridge(ctx context.Context, target string) (bool, bool, error) {
	interfaces, err := net.Interfaces()
	if err != nil {
		return false, false, coded("bridge_unreachable", "could not inspect network interfaces", err)
	}
	interfaceReady := false
	for _, networkInterface := range interfaces {
		if !strings.HasPrefix(networkInterface.Name, "utun") {
			continue
		}
		addresses, addressErr := networkInterface.Addrs()
		if addressErr != nil {
			continue
		}
		for _, address := range addresses {
			prefix, parseErr := netip.ParsePrefix(address.String())
			if parseErr == nil && deviceBridgeIPv6.Contains(prefix.Addr()) {
				interfaceReady = true
			}
		}
	}
	if !interfaceReady {
		return false, false, coded("bridge_unreachable", "RoamPair utun is not running", nil)
	}
	if address, parseErr := netip.ParseAddr(target); parseErr == nil && address.IsLoopback() {
		target = "fd42:6462:7269::2"
	}
	ping := exec.CommandContext(ctx, "/sbin/ping6", "-c", "1", target)
	if err := ping.Run(); err != nil {
		return true, false, coded("bridge_unreachable", "RoamPair iPhone peer did not answer IPv6 ping", err)
	}
	return true, true, nil
}

func listenerOpen(ctx context.Context, config Config) bool {
	dialer := net.Dialer{Timeout: config.ConnectTimeout()}
	connection, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(config.TargetBridgeIP, itoa(config.RemotePairingPort)))
	if err != nil {
		return false
	}
	_ = connection.Close()
	return true
}

func itoa(value int) string {
	return strconv.Itoa(value)
}

func validateBuildMetadata(metadata BuildMetadata) error {
	if metadata.Version != ModuleVersion || metadata.LinkCoreCommit != PinnedLinkCoreCommit {
		return coded("build_metadata_invalid", "binary version or Link Core commit does not match the pinned module", nil)
	}
	if len(metadata.PatchSHA256) != 64 {
		return coded("build_metadata_invalid", "binary has no valid downstream patch hash", nil)
	}
	for _, character := range metadata.PatchSHA256 {
		if !strings.ContainsRune("0123456789abcdef", character) {
			return coded("build_metadata_invalid", "binary downstream patch hash is malformed", nil)
		}
	}
	return nil
}

func Doctor(ctx context.Context, profilePath string, metadata BuildMetadata) (DoctorReport, error) {
	report := DoctorReport{
		MacOS:          runtime.GOOS == "darwin",
		Arm64:          runtime.GOARCH == "arm64",
		BuildVersion:   metadata.Version,
		LinkCoreCommit: metadata.LinkCoreCommit,
		PatchSHA256:    metadata.PatchSHA256,
	}
	if !report.MacOS || !report.Arm64 {
		return report, coded("platform_unsupported", "RoamPair requires macOS arm64", nil)
	}
	if err := validateBuildMetadata(metadata); err != nil {
		return report, err
	}
	report.BuildMetadataValid = true
	config, err := LoadConfig(profilePath)
	if err != nil {
		return report, err
	}
	report.ProfileValid = true
	if err := ValidatePairRecord(config); err != nil {
		return report, err
	}
	report.PairRecordValid = true
	present, reachable, err := validateBridge(ctx, config.TargetBridgeIP)
	report.BridgeInterfaceReady = present
	report.BridgeReachable = reachable
	if err != nil {
		return report, err
	}
	report.RemoteListenerOpen = listenerOpen(ctx, config)
	if report.RemoteListenerOpen {
		report.RemoteListenerStatus = "open"
	} else {
		report.RemoteListenerStatus = "cold"
	}
	return report, nil
}

func IsBridgeAddress(value string) bool {
	address, err := netip.ParseAddr(strings.TrimSpace(value))
	return err == nil && deviceBridgeIPv6.Contains(address)
}
