# Security

Palmpad lets an iPhone move the pointer, type and control a Mac, so its job is to make sure only your iPhone can.

## How it works

- **Pairing is in person.** The Mac shows a QR code holding a one-time token and the Mac's certificate fingerprint. The code works once and expires after five minutes. Scanning it is the only way to pair.
- **Both sides are pinned.** Each device has its own self-signed certificate, kept in its keychain. After pairing, the iPhone trusts only that Mac's certificate, and the Mac trusts only the certificates of iPhones it has paired.
- **Mutual TLS 1.3.** Every connection is encrypted, and both certificates are checked during the handshake, before the Mac reads a single message. A device that isn't paired never gets to send input.
- **Nearby only.** The Mac listens on the local network and Apple's peer-to-peer Wi-Fi link (the one AirDrop uses), never on VPN, tunnel or cellular interfaces. There is no relay server and no internet access.
- **You can see and stop it.** The Mac notifies you when an iPhone connects or disconnects. Its menu bar shows who's connected, with Disconnect, and a switch that turns remote control off. Only one iPhone can be connected at a time.
- **Forgetting is immediate.** Forgetting an iPhone on the Mac disconnects it and it has to pair again.

What it doesn't protect against: someone who can unlock your paired iPhone can control your Mac while they're near it, the same as someone sitting at your Mac.

## Reporting a vulnerability

Please don't open a public issue for a security problem. Use GitHub's private vulnerability reporting on this repository (Security, Report a vulnerability), and include what you found and how to reproduce it.
