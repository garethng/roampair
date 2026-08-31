package linkcore

import "time"

const bridgeStatusPort = 51890

type BridgeStatus struct {
	State            string `json:"state"`
	LastErrorCode    string `json:"last_error_code"`
	Generation       uint64 `json:"generation"`
	SessionLossCount uint64 `json:"session_loss_count"`
	InstallCount     uint64 `json:"install_count"`
	ObservedAt       string `json:"observed_at"`
}

func bridgeStatusFromSnapshot(snapshot Snapshot) BridgeStatus {
	return BridgeStatus{
		State:            snapshot.State,
		LastErrorCode:    snapshot.LastErrorCode,
		Generation:       snapshot.Generation,
		SessionLossCount: snapshot.SessionLosses,
		InstallCount:     snapshot.InstallCount,
		ObservedAt:       time.Now().UTC().Format(time.RFC3339Nano),
	}
}
