# Mac and PC link: exact bytes, version 1

`|` joins bytes. Numbers are big-endian. Text is ASCII without an ending zero. H is SHA-256. Public keys are 64 bytes (x, y), signatures 64 bytes (r, s) with ECDSA P-256 over SHA-256, random values 32 bytes. Refuse public keys that aren't on the curve.

This replaces the summary in `Link Design.md` where they differ. Two changes: pairing needs no one-time keys, because the compared number already covers the lasting keys; and lasting keys and signatures are sent encrypted on normal connections, so a stranger sees only random bytes.

## Frames
`length (4) | body`. The length counts the body only. Before proof a body is at most 4096 bytes, afterwards 8 MB (8,388,608). Check the length before reading the body.

## Pairing (only while both pairing windows are open; frames not encrypted)
1. PC -> Mac: `20 | 01 | commit`, commit = H("macwindow/1 commit" | PCpub | PCrand)
2. Mac -> PC: `21 | 01 | MACpub | MACrand`
3. PC -> Mac: `22 | PCpub | PCrand | sig("macwindow/1 pair pc" | P)`
4. Mac -> PC: `23 | sig("macwindow/1 pair mac" | P)`

P = H("macwindow/1 pair" | commit | MACpub | MACrand | PCpub | PCrand)

The Mac checks the commitment and the signature before step 4. The number = first 8 bytes of H("macwindow/1 number" | P) as an unsigned number, modulo 1,000,000, shown with six digits. Each side shows it only after its own checks pass, and saves the other's key only when its own user confirms.

## Connection
1. PC -> Mac: `10 | 01 | PCone | PCrand | side (1: 0 left, 1 right) | width (2) | height (2)`
2. Mac -> PC: `11 | 01 | MACone | MACrand`

PCone and MACone are one-time public keys, new for every connection and thrown away after use.
- T = H("macwindow/1 connect" | body 1 | body 2)
- Z = ECDH x value, 32 bytes, big-endian (reverse what CNG returns)
- K = HKDF-SHA256(secret Z, salt T, info "macwindow/1 keys", 64 bytes). First 32: PC -> Mac key. Last 32: Mac -> PC key.

From here every body is encrypted: AES-256-GCM, nonce = 4 zero bytes | counter (8), one counter per direction from 0, extra data = the 4 length bytes, body = encrypted bytes | tag (16).

3. PC -> Mac: `01 | PCpub | sig("macwindow/1 connect pc" | T | PCpub | MACpub)`
4. Mac -> PC: `02 | sig("macwindow/1 connect mac" | T | PCpub | MACpub)`

The Mac first checks that PCpub is the paired key, then the signature, and only then sends 4. The PC accepts nothing before 4 is checked. Any failure closes the connection without a reason; the reason goes in the local log. All of this must finish within 5 seconds.

## Exact body sizes before proof
Refuse anything else. Pairing: 34, 98, 161, 65. Connection steps 1 and 2: 103, 98. Steps 3 and 4 after decryption: 129, 65.

## Messages after proof (first byte, hex)
- `10` picture, Mac -> PC: key picture flag (1) | time (8) | H.264. The time is the one exception to big-endian: a 64-bit floating point number of milliseconds, little-endian. The PC sends it back in its reports.
- `11` state text, Mac -> PC
- `12` input JSON, PC -> Mac
- `13` ping, `14` pong, either way. A pong repeats what followed the ping, up to 64 bytes, and an empty ping is answered too. The Mac pings every 4 seconds and closes after 15 seconds without any message.

## Finding the Mac
- Bonjour `_macwindow._tcp`, text fields `v=1` and `id=` 32 hex characters, made at random once. The port is the one in the record, the same for pairing and connecting. Default 41731, also used for a typed address.
- The PC takes the id from the record the person picked. It is only a hint for finding the Mac again; the key decides.
- One connection per window, so two for left and right. At most 4 unproven connections in all, and 2 per address.

## What others can see
Someone listening sees only random bytes after connection step 2. Someone pretending to be the Mac can get the PC's public key and one signature, which is useless elsewhere because T covers both one-time keys.

If one person confirms the number and the other declines, only one computer thinks it is paired. If the Mac closes at connection step 4, the PC suggests pairing again.

## Test values
`Link Test Values.json`. Its private keys are made from public text and are for tests only. Signatures differ every time they are made, so check the ones given instead of comparing.
