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

## Sharing: clipboard and files (after proof, either way)
Only what the person copies or drops is sent. Nothing is sent when the copied item is marked private (Mac: `org.nspasteboard.ConcealedType` or `TransientType`; PC: the `ExcludeClipboardContentFromMonitorProcessing` format). A computer never sends back what it just received.

- `15` clipboard text: UTF-8, lines end with `\n` only (the PC turns `\r\n` into `\n` before sending and back after receiving). At most 8,000,000 bytes; longer text isn't sent.
- `16` offer: JSON `{"id":1,"drop":false,"files":[{"name":"clip.mov","size":123}]}`. `id` is the offering side's own number, new for each offer (1, 2, 3, ... per connection). `drop` is true for a drag and drop, false for a copy. 1 to 1000 files, no folders (they are left out). `name` is the file's last path part, `size` its exact byte count.
- `17` answer, from the receiving side: JSON `{"id":1,"go":true}`. Data follows only after `go` true. `go` false declines, and at any later time it stops the transfer.
- `18` data, from the offering side: `id (4) | bytes`, 1 to 262,144 bytes. The files' bytes in offer order, back to back.
- `19` file done, from the offering side: `id (4) | H(file)`, once per file right after its last byte (straight away for an empty file).
- `1A` stop, from the offering side: `id (4)`. The file changed, couldn't be read, or a newer copy replaced it.
- `1B` written, from the receiving side: `id (4)`, once for every data message, after its bytes are on disk.

Rules:
- The offering side keeps at most 4 data messages (1 MB) that have no `1B` yet. Counting only what the app still holds isn't enough: the system's own send buffer takes many MB and pictures would wait behind it (measured: 12 ms became 115 ms). With the `1B` count, at most 1 MB is ahead of a picture, about 9 ms on gigabit, and a slow disk slows the sender instead of filling memory. Reading and writing files never happens on the thread that handles input.
- The receiver writes each file to a hidden temporary name in the destination folder, refuses more bytes than offered, checks the size and hash at `19`, then renames it. It never overwrites: `clip.mov` becomes `clip (2).mov`, `clip (3).mov` and so on. A stop, a wrong hash or a closed connection removes the unfinished file. A fault stops that transfer (answer `go` false), not the connection.
- The receiver declines when the disk would be left with less than 1 GB, and when the sizes add up past 2^63 (checked addition, never wrapping).
- Names are made safe the same way on both sides: keep the part after the last `/` or `\`; remove control and direction characters (U+0000 to U+001F, U+007F to U+009F, U+200B to U+200F, U+202A to U+202E, U+2060 to U+2069, U+FEFF); replace each of `< > : " | ? *` with `_`; remove spaces from the start and spaces and dots from the end; an empty name becomes `file`; a Windows device name before the first dot (CON, PRN, AUX, NUL, COM1 to COM9, LPT1 to LPT9, any case) gets `_` in front; longer than 200 bytes is cut at a character, keeping an extension of up to 20 bytes.
- Where files go: the receiver's Downloads folder. A drop on the PC's desktop goes to the PC's Desktop folder. After a copy arrives, the receiver's clipboard holds the received files (if nothing else was copied meanwhile), so paste works in Finder and Explorer.
- Copies go through one window only, the sharing window: left if it is connected, otherwise right. The Mac sends text and copy offers only there and takes them only from there (both PC windows watch the clipboard). Drops go through the window they happened on. A newer copy on either computer stops copies still in progress.
- Dragging out of a Mac window: input `u` carries `"out":true` when the button is let go outside both Mac windows. If a file drag started on the Mac since the press, the Mac cancels that drag (Escape) before letting go, then offers the dragged files with `drop` true.
- Dropping files on a Mac window: the PC offers them with `drop` true; they go to the Mac's Downloads folder.
- The PC sees one copy as two clipboard changes, so a copy identical to the one before within 1.5 seconds isn't sent again. The Mac ignores text that is already on its pasteboard.
- An older app ignores these kinds (PC) or closes the connection on them (Mac), so update both.

## Finding the Mac
- Bonjour `_macwindow._tcp`, text fields `v=1` and `id=` 32 hex characters, made at random once. The port is the one in the record, the same for pairing and connecting. Default 41731, also used for a typed address.
- The PC takes the id from the record the person picked. It is only a hint for finding the Mac again; the key decides.
- One connection per window, so two for left and right. At most 4 unproven connections in all, and 2 per address.

## What others can see
Someone listening sees only random bytes after connection step 2. Someone pretending to be the Mac can get the PC's public key and one signature, which is useless elsewhere because T covers both one-time keys.

If one person confirms the number and the other declines, only one computer thinks it is paired. If the Mac closes at connection step 4, the PC suggests pairing again.

## Test values
`Link Test Values.json`. The `share_` values are sharing messages sealed with the Mac -> PC key at counters 1, 2 and 3; `name_cases` lists names and what they become, one pair per line, separated by a tab. Its private keys are made from public text and are for tests only. Signatures differ every time they are made, so check the ones given instead of comparing.
