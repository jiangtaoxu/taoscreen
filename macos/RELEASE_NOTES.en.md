# TaoScreen Release Notes

English · [简体中文](RELEASE_NOTES.md)

- **Fewer Keychain prompts.** TaoScreen accesses the Keychain silently at startup and when renewing your session in the background. If you need to sign in again, open **Account Connect**.
- **One-click reconnection for trusted devices.** On the first Tailscale connection, the host Mac can remember the device and grant unattended access in the same approval. Next time, choose **Connect Without Password**.
- **Unlock after verification.** Trusted devices with control permission can unlock a remote Mac using a saved password. The password stays in the controlling Mac’s local Keychain with iCloud sync disabled. When you choose to unlock, verify with Touch ID or that Mac’s login password.
