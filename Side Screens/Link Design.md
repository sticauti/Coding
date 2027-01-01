# Mac and PC link: design

Exact bytes: `Link Bytes.md`.

Goal: a Mac screen in a window on a PC, over the home network, with no other software. The Mac app sends the picture, the PC app shows it and sends input back. Works without AgentBar and gets on well with it.

## Finding each other
- The Mac announces itself on the local network with Bonjour, service `_macwindow._tcp`. The record holds only a protocol version and a random device id. The name shown is the Mac's own computer name, and only while its pairing window is open.
- The PC looks with Windows' built-in DNS-SD calls (`DnsServiceBrowse`). If nothing is found, an address can be typed. The PC searches only while connecting and never listens.
- After pairing, the PC finds the Mac by the random id, so a changed address doesn't matter.
- One TCP port for everything. The Mac listens only when a PC is paired or its pairing window is open, over IPv4, and accepts private and link-local addresses only.

## Keys
- Each computer makes its own lasting P-256 signing key: Secure Enclave on the Mac, security chip (TPM) on the PC. If a PC has no usable chip, a Windows software key marked non-exportable, and the app says so.
- Private keys never leave the computer. There is no shared password and no account.

## Pairing, once
1. The person opens "Pair" on both computers. Pairing is off at all other times and closes after two minutes. Once the number shows, there are five minutes to compare it, because one monitor may show only one computer at a time. The PC keeps showing it for six.
2. PC -> Mac: a commitment, SHA-256 of (PC public key, PC random 32 bytes).
3. Mac -> PC: Mac public key, Mac random 32 bytes.
4. PC -> Mac: the values it committed to. The Mac checks them against the commitment.
5. Both show the same 6-digit number, made from a hash of everything above. The person checks they match and confirms on **both** computers. Both computers also sign the exchange with their lasting keys, so neither can offer a key it doesn't hold. Only then does each save the other's public key.
The commitment stops an attacker in the middle from searching for a matching number. Three failed or cancelled tries close pairing.

## Every connection
- Both sides send a fresh one-time P-256 key and 32 random bytes, then sign the whole exchange, including their role, the version, the window size and side, with their lasting key. The PC signs first, and the Mac answers only after checking it, so strangers learn nothing. An unknown or wrong key ends the connection.
- One-time ECDH, then HKDF-SHA256 over the exchange, gives one key per direction. Old traffic stays secret even if a computer is stolen later.
- Every message is AES-256-GCM, nonce = 4 zero bytes and an 8-byte big-endian counter from 0, 16-byte tag at the end. A wrong tag, a repeat or a gap ends the connection. No unencrypted mode and no falling back to an older version.
- Only system crypto: CryptoKit on the Mac, Windows CNG on the PC. Public keys are 64 bytes (x, y), signatures 64 bytes (r, s), big-endian.
- A lost key gets its own "not paired any more" message on both sides.
- Limits before proof: 4 connections at a time, 5 seconds, 4 KB per message.

## Messages
4-byte length (at most 8 MB, and covered by the message check), then the encrypted message; its first byte is the kind (picture, input, state, ping). This replaces WebSocket, so there is one simple format. Pictures stay H.264.

## Clipboard and files
Copied text, copied files and dropped files travel over the same proven, encrypted connection as new message kinds: no new port, listener or protocol. Only what the person copies or drops is sent. Files are offered first, sent in pieces of at most 256 KB with no more than 1 MB unconfirmed by the receiver, so the picture keeps flowing; they are streamed to disk under a hidden name, checked by size and SHA-256, and only then renamed, never over an existing file. They land in Downloads (a drop on the PC's desktop: Desktop), and after a copy the clipboard holds them, so paste works in Finder and Explorer. Exact bytes: "Sharing" in `Link Bytes.md`.

## Permissions and privacy
- Mac: Screen Recording and Accessibility, each asked for with a plain reason, when first needed. Local Network is asked by macOS.
- PC: no admin rights.
- Nothing is sent to the internet. Logs hold no addresses, keys, names or anything typed.
- "Forget this computer" on either side removes the pairing at once.

## Moving from today's version
Today's version uses Tailscale for encryption, so its messages are not encrypted by the app itself. The new version must never listen on the home network until the encryption above is in place. This pair of computers pairs again once.

## Before anyone else gets it
An independent review of the pairing and connection code. Both sides check themselves against the same written test values, so neither can be wrong alone.
