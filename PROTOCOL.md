# OpenDisplay Wire Protocol

**Protocol version (`pv`): 3** &nbsp;|&nbsp; Status: **normative** for `pv <= 3`

This document specifies the wire protocol spoken between an OpenDisplay
*sender* (the machine whose desktop is extended, the Mac app today) and an
OpenDisplay *receiver* (the device that shows the extra display, the
iPhone/iPad app today). It describes everything that crosses the socket and
nothing that happens on either side of it: display creation, capture,
encoding, decoding, rendering, and input injection are implementation
details of each end and are out of scope (see [Appendix B](#appendix-b-implementers-notes-non-normative)
for non-normative hints).

Two companion documents:

* [COMPATIBILITY.md](COMPATIBILITY.md) is the policy for *evolving* this
  protocol: version negotiation rationale, the additive-by-default rule, and
  the two-phase procedure for breaking changes. This document describes the
  wire as it is; that one describes how it changes.
* [README.md](README.md) gives the product-level overview.

### Naming

The protocol is named the **OpenDisplay protocol** after the product. For
historical reasons the Bonjour service type is `_opensidecar._tcp` (the
project's original name) and it stays that way: renaming it would break
every deployed peer for zero functional gain. Do not read anything into the
mismatch.

### No support commitment

This specification exists so that independent implementations can
interoperate with the official apps and with each other. Publishing it is
**not** a commitment to ship official apps for other platforms, to keep
the protocol frozen, or to support third-party implementations. Issues
caused by third-party clients should be reported to those projects.

### Conventions

The key words MUST, MUST NOT, SHOULD, SHOULD NOT, and MAY are to be
interpreted as described in [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).
Every requirement applies to `pv` 3 unless a different version is called
out. "The official apps" means the Mac sender and iOS receiver in this
repository; their behavior is cited as illustration, not as requirement,
unless marked normative.

---

## 1. Roles and transport

* The **receiver listens** on TCP port **9000** and advertises itself.
* The **sender connects** to the receiver.

This role assignment is the most load-bearing decision in the protocol and
MUST be preserved: because the receiver is always the listening end, the
sender reaches it identically over WiFi (dial the discovered address) and
over USB (dial a tunneled port), and one code path serves both transports.

* The protocol runs over a **single TCP connection**. Video, control
  messages, and telemetry all share it, in both directions. The one
  optional exception is the UDP cursor side channel (section 6.3), which
  carries nothing a receiver cannot also get over TCP.
* The **stock** protocol has no TLS and no authentication at `pv` 3: it was
  designed for trusted local networks and direct cables. The **custom
  build** of the apps (this fork) secures the transport without touching
  anything from section 3 on, which runs unchanged inside the secured
  stream:
  * **USB** (section 2.2) stays plaintext. usbmuxd delivers the connection
    to the receiver from loopback, and the cable itself is the trust
    anchor.
  * **WiFi/LAN** runs only over **TLS 1.2 with a pre-shared key**, on base
    port + 2 (9002), after a one-time code pairing (section 2.3). A custom
    receiver refuses every non-loopback connection to its plaintext port,
    and a custom sender never dials plaintext over the network.
  * **Remote access** from outside the LAN uses its own binding with the
    dialing roles reversed, TLS 1.2 PSK plus a Secure Enclave signature
    bound to the TLS session, and a USB-only pairing (section 2.4).

  A custom peer is therefore **not** interoperable with a stock peer over
  the network; over USB it is.
* Implementations SHOULD disable Nagle's algorithm (TCP_NODELAY); input
  events are tiny packets and coalescing them reads as input lag.
* A receiver serves **one sender at a time**. When a new inbound connection
  arrives while one is active, the receiver MUST adopt the new connection
  and drop the old one (the official receiver cancels the old connection
  and resets its decoder state).

## 2. Transport bindings

The core protocol is transport-agnostic beyond "a TCP byte stream to port
9000 on the receiver". How the sender finds that port is a *binding*. Two
stock bindings exist today (2.1, 2.2); the custom build adds two more
(2.3, 2.4). Ports to other platforms MAY define their own (for
example an Android receiver reachable over `adb reverse`) without touching
anything else in this document.

### 2.1 WiFi / LAN (Bonjour)

The receiver advertises a Bonjour (mDNS/DNS-SD) service:

* **Type:** `_opensidecar._tcp`
* **Name:** a human-readable, user-editable device name (defaults to the
  device's name). The name is display-only. It MUST NOT be used as a device
  identity: users rename devices, and two devices can share a name.
* **TXT record keys:**

| Key | Value | Since | Meaning |
|---|---|---|---|
| `id` | UUID string | pv 1 era | Stable per-install identity. MUST equal the `id` later sent in `hello`. Lets a sender recognize "same device, different transport/name". |
| `pv` | decimal integer as string, e.g. `"3"` | pv 2 | The receiver's protocol version. Absent means `pv` 1. Lets a sender evaluate compatibility before dialing. |

Senders MUST tolerate an absent TXT record and absent keys (pre-`pv` 2
receivers advertise neither).

### 2.2 USB (Apple devices)

For iPhones/iPads on a cable, the sender dials through **usbmuxd**, the
device-multiplexing daemon that ships with macOS and is available on Linux
and Windows via [libimobiledevice](https://libimobiledevice.org). The
sender asks usbmuxd to `Connect` to TCP port 9000 on the chosen device;
after the `OK` result the usbmuxd socket becomes a transparent byte pipe
and the protocol proceeds exactly as over WiFi.

Bonjour plays no role on this path. The official receiver classifies a
connection arriving from loopback as "USB" purely for its stats display;
this has no protocol significance.

In the custom build, arriving from loopback does carry significance: it is
the only way a plaintext connection is accepted at all (section 2.3).

### 2.3 Paired WiFi (custom build)

This binding replaces 2.1 in the custom build. Stock peers do not speak it,
and a custom receiver does not accept a stock sender over the network.
It applies to the iOS/iPadOS receiver and to the Mac receiver app alike.

**Ports.** "Base" is the receiver's stream port, 9000 by default.

| Port | Transport | Bound when | Bonjour | Purpose |
|---|---|---|---|---|
| base (9000) | TCP, plaintext | always | not advertised | USB only: a connection whose peer address is not loopback MUST be refused |
| base + 1 (9001) | UDP | never | — | The cursor side channel (6.3) is not offered: it is unauthenticated. `hello` carries no `cursorPort` |
| base + 2 (9002) | TCP, TLS 1.2 PSK | at least one Mac is paired | `_opensidecar._tcp`, TXT `id`, `pv`, `tls=1` | WiFi/LAN sessions |
| base + 3 (9003) | TCP, plaintext | only while the receiver's pairing screen is open, at most 120 s | `_opensidecar._tcp`, name + `" (appairage)"`, TXT `id`, `pair=1` | Code pairing dialogue |
| base + 4 (9004) | TCP, plaintext | see 2.4 | not advertised | Remote-access pairing, loopback only (2.4) |

Both advertised listeners reuse the stock service type and are told apart by
their TXT flag: macOS authorizes Bonjour browsing per service type and keeps
the list an app had when Local Network access was granted, so a new type
would be refused on an already-authorized Mac. A custom sender MUST dial only
results flagged `tls=1` for sessions and only results flagged `pair=1` for
pairing; it MUST NOT dial a receiver over the network in plaintext.

**Pairing dialogue.** The sender dials the pairing listener. Messages are
UTF-8 JSON objects, **one per line** (terminated by `\n`, 0x0A), not
length-prefixed; a peer MAY close the dialogue once more than 16 KiB is
buffered without a newline. Binary values are standard base64 (RFC 4648
section 4, padded).

| Step | Direction | `type` | Fields |
|---|---|---|---|
| 1 | sender → receiver | `pairHello` | `macID` (the sender's pairing ID, a UUID string), `macName`, `commit` = SHA-256(sender X25519 public key), 32 bytes |
| 2 | receiver → sender | `pairKey` | `id` (the receiver's install ID, as in TXT `id`), `pk` = receiver X25519 public key (raw, 32 bytes) |
| 3 | sender → receiver | `pairReveal` | `pk` = sender X25519 public key (raw, 32 bytes) |
| 4 | sender → receiver | `pairConfirm` | `tag` = HMAC-SHA256(key = secret, message = `"mac-confirm"`) |
| 5 | receiver → sender | `pairDone` | `tag` = HMAC-SHA256(key = secret, message = `"receiver-confirm"`) |
| any | either | `pairAbort` | none |

The receiver MUST check that `pairReveal.pk` hashes to the committed value.
With `M` the sender's and `R` the receiver's raw X25519 public keys and `Z`
their X25519 shared secret:

* `code` = the first 4 bytes of SHA-256(`"opendisplay-pairing-code-v1"` ‖ `M`
  ‖ `R`) read as a big-endian unsigned integer, modulo 1 000 000, written as
  6 decimal digits with leading zeros.
* `secret` = HKDF-SHA256(IKM = `Z`, salt = `M` ‖ `R`, info =
  `"opendisplay-psk-v1"`, L = 32).

The receiver shows `code` after step 3; the user types it on the sender,
which sends `pairConfirm` only when it matches (the official sender aborts
after 3 wrong entries). The receiver checks the tag, asks its user to accept
the sender, stores (`macID`, name, `secret`), and answers `pairDone`; the
sender checks that tag and stores (`id`, name, `secret`). Any unexpected,
malformed or out-of-order message, a bad tag, a rejection or the 120 s
timeout ends the attempt with `pairAbort` and nothing stored. Because the
sender commits to `M` before seeing `R`, a man in the middle cannot search
for a key pair that gives both sides the same code; it ends up with a
different code on each side.

**Session.** The sender dials base + 2 with TLS **1.2 only** and the single
cipher suite `TLS_PSK_WITH_AES_128_GCM_SHA256` (0x00A8, RFC 5487), PSK
identity = the UTF-8 bytes of `macID`, PSK = `secret`. The receiver's
listener holds the PSK of every paired sender and selects it by identity.
Once the handshake completes, the protocol of sections 3 to 9 runs
unchanged inside TLS. Forgetting a pairing on the receiver rebuilds its
TLS listener and drops a live network session admitted under it; forgetting
it on the sender stops the sender from dialing.

### 2.4 Remote access (custom build)

Remote access lets an iPhone or iPad reach its Mac from outside the local
network, over IPv6 or an overlay network such as Tailscale. A phone on a
cellular network usually sits behind carrier NAT and cannot be dialed, so
on this binding the **dialing roles are reversed**: the **Mac listens** and
the **device dials**. Only the transport roles flip. At the message level
the device is still the receiver and the Mac the sender: the device sends
`hello` first and everything from section 3 on applies, with the changes
listed below.

The Mac's port can be reached from the whole Internet, so this binding is
stricter than 2.3. Remote access is defined between the Mac sender and the
iOS/iPadOS receiver only; the Mac receiver app does not implement it.

#### 2.4.1 Identities

* Each end MUST hold a long-term **P-256 signing key generated in its Secure
  Enclave**, non-exportable. A peer without a usable Secure Enclave MUST NOT
  offer remote access: there is no software fallback, because a software
  key can be copied, and ruling out a copied identity is the point.
* A public key is sent as its X9.63 uncompressed form (65 bytes). Signatures
  are ECDSA P-256 over SHA-256 of the message, encoded raw as `r` ‖ `s`
  (64 bytes).
* A peer's **fingerprint** is the lowercase hex of the first 16 bytes of
  SHA-256(its X9.63 public key): 32 characters. Peers MUST be stored and
  looked up by fingerprint, never by a name or ID the peer chose, so that
  one pairing cannot overwrite another.
* Each pairing has its own 256-bit secret (the TLS PSK). At rest it MUST be
  protected so that a copy of the stored data on another machine is
  useless; the official apps seal it with ECIES to a second, Secure
  Enclave key-agreement key (ephemeral P-256, HKDF-SHA256 with salt = the
  ephemeral public key and info `"opendisplay-remote-seal-v1"`, AES-256-GCM).

#### 2.4.2 Ports

| Port | Where | Transport | Bound when |
|---|---|---|---|
| base + 4 (9004) | device | TCP, plaintext, **loopback only** | only after the user opens the remote-pairing screen, at most 120 s, one Mac at a time |
| 9010 (user-configurable) | Mac | TCP, TLS 1.2 PSK, all interfaces | only while the user has enabled remote access (off by default) |

Neither listener is advertised over Bonjour. The device listener MUST
refuse any connection whose peer address is not loopback: it is meant to be
reached only through usbmuxd. The Mac SHOULD NOT listen while no remote
peer is paired.

#### 2.4.3 USB pairing

Remote access exists **only** for peers paired by this dialogue. A code
pairing over WiFi (2.3) MUST NOT create or modify a remote peer. The Mac
reaches the device's pairing listener through usbmuxd (`Connect` to base +
4, as in 2.2), so the cable proves which two devices are talking; both
screens then show a code derived from the whole exchange, and the user
accepts on both.

The dialogue uses the line framing of 2.3 (one JSON object per line,
base64 per RFC 4648 section 4):

```
Mac    -> device  rpCommit  {v, c}
device -> Mac     rpHello   {v, name, sk, ek, iid}
Mac    -> device  rpHello   {v, name, sk, ek, pid}
          (both screens show code(T); the user accepts on each device)
Mac    -> device  rpConfirm {sig, addrs, port}
device -> Mac     rpConfirm {sig}
either            rpAbort   {}
```

**`rpCommit`.** The Mac fixes its whole hello (including its fresh `ek` and
`pid`) before the dialogue starts and sends only a commitment to it: `c` is
the base64 of

```
C = SHA-256( "opendisplay-remote-commit-v1" 0x00 "mac"
             ‖ LV(mac.sk) ‖ LV(mac.ek) ‖ LV(mac.name) ‖ LV(mac.pid) ‖ LV("") )
```

(`LV` and the normalized `name` as for `T` below; the last field is an
empty install ID). The device sends its own `rpHello` only after receiving
`rpCommit`, and on receiving the Mac's `rpHello` it MUST recompute `C` and
abort unless it equals the commitment. The Mac sends its `rpHello` only
after receiving the device's. So each side's hello is fixed before it can
know the other's: neither a peer nor a man in the middle playing either
role can try hello variants (a different `name` or `iid` costs nothing)
until the codes on both screens match.

**`rpHello`** fields:

| Field | Sent by | Value |
|---|---|---|
| `type` | both | `"rpHello"` |
| `v` | both | `1`, the version of this scheme. A hello with any other `v` MUST be rejected |
| `name` | both | Display name, non-empty, at most 64 characters |
| `sk` | both | Long-term Secure Enclave signing public key, X9.63, 65 bytes, base64 |
| `ek` | both | A fresh X25519 public key for this pairing only, raw, 32 bytes, base64 |
| `pid` | Mac | The PSK identity the Mac assigns to this pairing: 16 random bytes as 32 **lowercase** hex characters. Random, so it reveals nothing about either device |
| `iid` | device, optional | The device's install ID (TXT/`hello` `id`), at most 64 characters, so the Mac can recognize the device on USB and WiFi sessions |

A peer MUST reject a hello whose `sk` is not a valid P-256 point, whose
`ek` is not a valid X25519 key, or (from the Mac) whose `pid` is not 32
lowercase hex characters. Before hashing, both sides normalize each `name`:
remove Unicode control (Cc) and format (Cf) characters (bidi overrides
included), trim surrounding whitespace, keep at most 64 characters, and
substitute `"Mac"` / `"Appareil"` for an empty result. `iid` is truncated
to 64 characters.

**Transcript.** Both sides compute

```
T = SHA-256( "opendisplay-remote-pair-v1"
             ‖ LV(mac.sk) ‖ LV(mac.ek) ‖ LV(mac.name) ‖ LV(mac.pid)
             ‖ LV(dev.sk) ‖ LV(dev.ek) ‖ LV(dev.name) ‖ LV(dev.iid) )
```

where the leading label is its raw ASCII bytes (no length, no terminator),
`LV(x)` is a 4-byte big-endian unsigned length followed by the bytes of
`x`, keys are their decoded binary forms (65 and 32 bytes), text fields are
their UTF-8 bytes, and an absent `iid` is the empty string (length 0). Any
field changed in transit gives a different `T`, so a different code and
signatures that fail.

**Code.** The 6-digit code is the first 4 bytes of SHA-256(
`"opendisplay-remote-code-v1"` ‖ `T`) read as a big-endian unsigned
integer, modulo 1 000 000, with leading zeros. Both screens show it; the
user checks that they match and accepts on **each** device. A rejection on
either side sends `rpAbort`.

**PSK.** With `Z` the X25519 shared secret of the two `ek` keys:
`PSK` = HKDF-SHA256(IKM = `Z`, salt = `T`, info =
`"opendisplay-remote-psk-v1"`, L = 32). The ephemeral private keys MUST be
discarded after the pairing.

**`rpConfirm`.** A side sends its `rpConfirm` once its own user has
accepted, and not before. `sig` is the base64 signature, with its long-term
key, over the confirm payload

```
"opendisplay-remote-confirm-v1" 0x00 role 0x00 ‖ T
```

where `role` is the ASCII string `mac` or `device` naming the signer. The
Mac's confirm also carries `addrs` (array of strings: the hosts the device
should dial, in order of preference, as IP literals without brackets or
zone IDs, or DNS names) and `port` (integer, the Mac's remote listener
port); these are the initial values `remoteHost` (2.4.5) later updates. The
Mac sends its confirm as soon as its user accepts and MUST NOT wait for the
device's. The device sends its confirm only after its user accepted **and**
the Mac's confirm verified.

**Completion.** Each side stores the peer only when **both** hold: its own
user accepted, and the peer's `rpConfirm` signature verifies against the
`sk` from the peer's `rpHello`. The Mac stores the device under the
fingerprint of its `sk` with its name, `sk`, `iid`, `pid` and the protected
PSK; the device stores the Mac under the fingerprint of its `sk` with its
name, `sk`, `pid`, the protected PSK, `addrs` and `port`. A new record
replaces any existing record with the same fingerprint (the same peer
paired again) or the same `pid`.

**`rpAbort`** carries no other field and may be sent by either side at any
time. A malformed or unexpected message, a hello that fails validation, a
confirm signature that does not verify, a rejection on either screen, a
closed connection or the 120 s timeout ends the attempt: the side that
detects it sends `rpAbort` if it can, closes, and stores nothing. The
device closes its pairing listener when the attempt ends.

#### 2.4.4 Session establishment

1. The device dials the Mac's stored `addrs` (in order; an implementation
   MAY race them) on the stored `port`, with the TLS parameters of 2.3
   (TLS 1.2 only, `TLS_PSK_WITH_AES_128_GCM_SHA256`), PSK identity = the
   UTF-8 bytes of `pid`, PSK = the pairing's secret. The Mac's listener
   holds the PSK of every remote peer and selects it by identity. A wrong
   or unknown PSK fails the handshake. The Mac MUST close a connection that
   has not completed steps 1 to 4 within 5 s of being accepted (one budget
   for the handshake and the device's `rauth`), so an idle or non-TLS
   client holds nothing open. It SHOULD bound unauthenticated connections
   per source and in total, evicting the oldest rather than refusing new ones.
2. Both ends derive `E`, 32 bytes of keying material exported from this TLS
   session per RFC 5705 with label `"EXPORTER-opendisplay-remote-auth-v1"`
   and no context value.
3. The **device speaks first.** Its first frame, framed as in section 3
   (4-byte big-endian length, then JSON), is

   ```json
   {"type":"rauth","v":1,"pid":"<pid>","sig":"<base64>"}
   ```

   with `sig` = sign_device(auth payload(`device`)).
4. The Mac reads **exactly one** frame and nothing past it. It MUST close
   the connection, without sending anything, unless all of the following
   hold within the 5 s budget of step 1: the payload is
   1 to **1024** bytes; it parses as a JSON object; `type` is `"rauth"`; `v`
   is `1`; `pid` is 32 lowercase hex characters naming a paired remote peer;
   and `sig` verifies against that peer's pinned key over the auth payload
   with role `device` and that `pid`. A Mac whose TLS stack exposes the
   negotiated PSK identity SHOULD also require it to equal `pid`.
5. If the Mac will not run a session for this peer anyway (the user
   disconnected it, or it already has a live cabled session), it closes
   here without answering, so the device sees an authentication that did
   not complete rather than a session that dies at once. Otherwise it
   answers with its own first frame,

   ```json
   {"type":"rauth","v":1,"sig":"<base64>"}
   ```

   with `sig` = sign_mac(auth payload(`mac`)). Before this point the Mac
   MUST NOT send anything else, create a display, or act on any input.
6. The device reads exactly one frame (same limits) and verifies it against
   the Mac key it pinned for this `pid`. It MUST close the connection on
   failure and MUST NOT send `hello` before the check passes; it SHOULD
   give up after 5 s.
7. The session then proceeds as in section 9, starting with the device's
   `hello`.

The **auth payload** is

```
"opendisplay-remote-auth-v1" 0x00 role 0x00 pid 0x00 ‖ E
```

with `role` the ASCII `device` or `mac` naming the signer, `pid` its 32
ASCII characters, and `E` the 32 exported bytes. Because `E` is unique to
the TLS session, a signature can be neither replayed on another session
nor relayed between two sessions; because the key is in the Secure
Enclave, the PSK alone (for example lifted from a copied Keychain) does not
authenticate.

#### 2.4.5 `remoteHost`

Sender to receiver, additive (section 6 rules apply: a peer that does not
know it ignores it):

```json
{"type":"remoteHost","fp":"<mac fingerprint>","addrs":["2001:db8::1234","mac.example.ts.net"],"port":9010,"sig":"<base64>"}
```

| Field | Meaning |
|---|---|
| `fp` | The fingerprint (32 lowercase hex characters) of the sending Mac's remote identity |
| `addrs` | The hosts to dial, in order of preference, in the form of `rpConfirm.addrs` |
| `port` | The Mac's remote listener port, 1 to 65535 |
| `sig` | The Mac's long-term signature over `"opendisplay-remote-host-v1" 0x00 fp 0x00 port` (port in decimal ASCII) ‖ `LV(addr)` for each entry of `addrs` in order |

The Mac sends it on USB and remote sessions with a device it holds as a
remote peer (not on WiFi sessions, whose device identity is only claimed),
after the session starts and whenever its address set or port changes, so a
device follows a changed IPv6 prefix without pairing again. The device MUST
apply it only to the stored Mac whose fingerprint equals `fp` and only if
`sig` verifies against that Mac's pinned key, replacing its `addrs` and
`port`; it MUST ignore it otherwise, on whatever session it arrived. A
message with more than 16 entries, or an entry that is empty or longer
than 255 characters, is invalid. The Mac SHOULD list stable addresses (on macOS the
`secured` IPv6 address, not the rotating temporary ones), MUST NOT list
link-local addresses, and MAY add user-configured names or overlay-network
addresses (Tailscale).

#### 2.4.6 Session rules

These replace the corresponding rules of sections 6.3, 8.2 and 9 on a
remote session:

* **Liveness.** Each end treats more than **15 s** without any bytes from
  the other as a dead link (instead of 5 s: cellular paths stall). Both ends
  SHOULD still send `ping` every 2 s.
* **No cursor side channel.** The device MUST NOT offer `cursorPort` and the
  Mac MUST ignore it; cursor positions ride the TLS stream.
* **Reconnection belongs to the device.** The Mac never dials the device.
  After a drop the device SHOULD redial promptly (and back off on repeated
  failures), and the Mac SHOULD keep the session's display for a grace
  period at least as long as the liveness window, so a short cellular drop
  resumes the same desktop. `closing` ends the session; `sleeping` tears the
  display down and waits for the device to dial again.
* **Replacement.** A newly authenticated connection from a peer that already
  has a live remote session SHOULD replace it (section 1). A connection that
  has not completed 2.4.4 MUST NOT affect any live session.
* **Visibility.** The Mac SHOULD notify its user each time a remote session
  is opened, naming the device, so an unexpected use is noticed. A
  reconnection adopted into a session still in its grace period MAY be
  silent.
* **Cabled supersedes remote.** When a remote peer's device also arrives
  over USB, the Mac ends the remote session. A WiFi arrival does not, since
  its identity is only claimed.
* **Revocation.** Forgetting a remote peer on the Mac MUST remove its PSK
  from the listener and close any live session with it immediately.
  Forgetting the Mac on the device deletes the stored record; the device
  MUST then stop dialing it.

#### 2.4.7 Security notes (non-normative)

* Protected: the pre-authentication surface (a scanner gets a TLS PSK
  handshake that fails without a pairing secret, then at most one 1 KiB
  frame and 5 s), a stolen or copied Keychain, a Mac or device restored or
  migrated from a paired one (new Secure Enclave, new identity), a device
  paired with another Mac, and a passive or active network attacker.
* Not protected: TLS 1.2 with a plain PSK has **no forward secrecy**: whoever
  obtains a pairing's PSK later can decrypt recorded sessions of that
  pairing. TLS 1.3 PSK with (EC)DHE would fix this if the platform supports
  it (`tools/remote-spike.swift` checks). Malware running on the genuine,
  unlocked device can use its Secure Enclave key in place. The port's
  existence is visible to a scanner.

## 3. Framing

Every message in **both directions** is length-prefixed:

```
[4-byte payload length, unsigned, big-endian][payload]
```

* The length counts the payload only, not the 4 header bytes.
* A frame is either a **video frame** (section 5) or a **control message**
  (section 6), distinguished as described in section 4.
* **Receiver to sender**, the payload MUST be `1` to `2^20 - 1` bytes. The
  official sender treats a length of 0 or `>= 2^20` as a protocol error and
  stops reading control messages on that connection.
* **Sender to receiver**, no hard maximum is enforced, but control messages
  are constrained by the demux rule below and video frames SHOULD stay in
  the low megabytes (a keyframe of a large panel).
* TCP gives no message boundaries: receivers of either role MUST buffer and
  reassemble; a frame MAY arrive split across many socket reads or packed
  together with others in one read.

## 4. Channel demux (deprecated heuristic)

All receiver-to-sender frames are JSON control messages, so the sender
needs no demux.

Sender-to-receiver frames carry both H.264 video and JSON control messages
on the same connection. At `pv <= 3` the receiver distinguishes them
**heuristically**. A frame is a JSON control message if and only if all
three hold:

1. payload length `< 32768` bytes, and
2. the first byte is `{` (0x7B), and
3. the payload contains no NUL byte (0x00).

Anything else is a video frame. This works because Annex B start codes
(`00 00 00 01`) guarantee NUL bytes in every video frame, including video
frames that *begin* with `{` (the telemetry prefix, section 5.1).

Consequences that are **normative for senders**:

* A sender MUST NOT emit a control message that is 32768 bytes or longer,
  starts with anything but `{`, or contains a NUL byte. The largest
  official control message, the base64 cursor sprite (`cursorImg`), caps
  its PNG at 24000 bytes precisely to stay under this limit after base64
  expansion.
* A sender MUST NOT emit a video frame that satisfies the JSON test (this
  cannot happen with well-formed Annex B payloads).

**Deprecation.** This heuristic is a design debt, not a feature. It is
specified here so that `pv <= 3` implementations agree on it, and it is
**expected to be replaced by a typed frame header in `pv` 4** (a
discriminator between the length prefix and the payload). The change will
follow the two-phase procedure in COMPATIBILITY.md section 6: a release
that understands both framings, then, after adoption, a release that
requires the new one. Implementers SHOULD isolate the demux decision in
their code so the swap is cheap, and MUST NOT build features that depend on
the heuristic's edge cases (for example, deliberately sending binary
control data to route it to the video path).

## 5. Video

The video stream is **H.264 Annex B**, one *access unit* (one encoded
picture) per wire frame.

### 5.1 Frame layout

```
[optional telemetry prefix: JSON, no start codes]
[00 00 00 01][NALU] [00 00 00 01][NALU] ...
```

* **Telemetry prefix.** Everything before the first start code, if
  anything, is a JSON object stamped by the sender:
  `{"cap":<ms>,"snd":<ms>}` where `cap` is the capture timestamp and `snd`
  the send timestamp, both milliseconds since the Unix epoch on the
  sender's clock. Receivers MUST tolerate its absence and MUST ignore
  unknown fields; it exists only for latency measurement (combined with the
  clock offset from section 8.1). Senders SHOULD include it.
* **Start codes are always 4 bytes** (`00 00 00 01`). Senders MUST NOT emit
  3-byte start codes; receivers MAY therefore split on the 4-byte pattern
  only. (A receiver that also handles 3-byte codes works today by accident;
  do not rely on it in either direction.)
* **Keyframes carry their parameter sets.** Every IDR frame MUST be
  prefixed with the current SPS and PPS NALUs. Non-keyframes carry only
  slice data (plus optional SEI, which receivers MAY skip).
* All slices of one picture MUST travel in one wire frame; receivers SHOULD
  decode each wire frame as one sample.
* **No presentation timestamps** cross the wire. The stream is low-latency
  (no B-frames in the official sender); receivers display frames in arrival
  order, as fast as they arrive.

### 5.2 Stream changes

The encoded video size is chosen by the sender and MAY differ from the
panel size announced in `hello` (the official sender offers reduced-scale
quality presets). Receivers MUST take the video dimensions from the SPS,
never from `hello`.

When the stream changes size (device rotation, quality change), the sender
simply starts sending frames with new SPS/PPS. Receivers MUST detect the
parameter-set change, rebuild their decoder, and discard buffered frames
from the old format.

### 5.3 Keyframe recovery

A receiver that cannot decode (it joined mid-GOP, lost its decoder, or
resumed from background) requests a keyframe with the `kf` control message
(section 6.1). The sender MUST respond by making the next transmitted frame
an IDR (with SPS/PPS, per 5.1). Senders SHOULD also send an IDR unprompted
whenever a connection is (re)established, including replaying the last
captured frame if the screen is static and the capturer produces nothing.

## 6. Control messages

Control messages are JSON objects encoded as UTF-8, each in its own frame
(section 3), each with a **`type`** field holding a string discriminator.
All other fields are type-specific.

Two rules make the protocol evolvable, and both are **normative**:

* **Unknown `type` values MUST be ignored** (logging is fine, but at most
  once per type, not per message: input types arrive at hundreds of
  messages per second). A newer peer may send types this implementation
  predates; that is normal, not an error.
* **Unknown fields on a known type MUST be ignored**, and optional fields
  MUST be tolerated when absent. New fields are added without a version
  bump.

An unparseable control payload (not JSON, or no `type`) MUST be ignored,
not treated as fatal.

Numbers are JSON numbers; nothing distinguishes int from float on the wire.
Coordinates use the conventions of section 7.

### 6.1 Receiver to sender

| `type` | Since | Fields | Purpose |
|---|---|---|---|
| `hello` | pv 1 | `pixelsWide`, `pixelsHigh`, `scale`, `device`?, `id`?, `pv`?, `displayMaxFrameRate`?, `videoCaps`? | Identify the panel and receiver video capabilities; (re)sent on connect and on rotation |
| `ping` | pv 1 | `t` | Liveness + clock sync probe |
| `touch` | pv 1 | `phase`, `x`, `y`, `t`? | Finger input |
| `scroll` | pv 1 | `dx`, `dy` | Two-finger scroll |
| `magnify` | additive | `delta` | Pinch zoom |
| `pencil` | pv 3 | `phase`, `x`, `y`, `pressure`, `azimuth`, `altitude`, `rotation`, `t`? | Stylus input |
| `proximity` | pv 3 | `entering`, `x`, `y` | Stylus hover enter/leave |
| `kf` | pv 1 | none | Request an IDR (section 5.3) |
| `stats` | pv 1 | free-form | Receiver-side telemetry for the sender's log |
| `sleeping` | pv 2 | none | Device locked; session ends, reconnect on wake expected |
| `closing` | pv 2 | none | App quit; session ends for good |

**`hello`** MUST be the first message a receiver sends on every new
connection, because the sender sizes its virtual display from it and can do
nothing before it arrives.

* `pixelsWide`, `pixelsHigh` (int): the panel size in **physical pixels**,
  in the panel's **current orientation** (portrait swaps them).
* `scale` (number): the device's UI scale factor (2 or 3 on Apple
  hardware). The sender uses it to pick a sensible point-size for the
  virtual display.
* `device` (string, optional): device kind for UI text, `"iPhone"` or
  `"iPad"` from the official receiver. Free-form.
* `id` (string, optional): stable per-install UUID. MUST match the Bonjour
  TXT `id`. Senders use it to recognize the same physical device across
  transports and renames.
* `pv` (int, optional): the receiver's protocol version. **Absent means
  1** (every pre-handshake install).
* `cursorPort` (int, optional): a UDP port on the receiver that accepts
  cursor datagrams (section 6.3). Present only while that listener is
  actually bound. Absent means the receiver takes cursor positions over
  TCP only. Additive at `pv` 3, no bump.
* `addrs` (array of strings, optional): every IP address the receiver is
  reachable on (section 6.4). Link-local IPv6 entries carry no zone id.
  The receiver SHOULD re-send `hello` when this set changes (a cable
  plugged mid-session creates the interface the sender must probe).
  Additive at `pv` 3, no bump.
* `maxEncodeWide` / `maxEncodeHigh` (int, optional): the receiver's decode
  ceiling in pixels (section 6.5) — the largest stream it can sustain,
  independent of the panel size it announced. Additive at `pv` 3, no bump.
* `displayMaxFrameRate` (int, optional): the highest rate the physical display
  can present. This is a display fact, not a decoder guarantee. Absent means
  the legacy sender default of 60 FPS.
* `videoCaps` (array, optional): codec-specific decoder/presentation envelopes
  (section 6.5). Absent means the legacy H.264 contract. Additive at `pv` 3,
  no bump.

A receiver MUST re-send `hello` on the live connection whenever its
announced dimensions change (rotation). The sender rebuilds the display in
response; the official sender debounces this by 300 ms so an orientation
flurry settles into one rebuild, and replies to *every* `hello` with a
fresh `welcome` (receivers treat repeats idempotently).

**`ping`** carries `t` (number): milliseconds since the Unix epoch on the
receiver's clock. The sender MUST reply with `pong` echoing `t` (section
6.2, 8.1). Receivers SHOULD ping every ~2 s; see section 8.2 for why this
cadence is load-bearing.

**`touch`** carries `phase` (string): one of `"began"`, `"moved"`,
`"ended"`, `"cancelled"`; `x`, `y` (numbers): normalized position (section
7); `t` (number, optional): the event timestamp expressed **in the
sender's clock** (the receiver adds its measured clock offset before
stamping, so the sender can compute input latency without its own sync).
Senders MUST tolerate an absent `t` (it is omitted until the offset is
known).

**`scroll`** carries `dx`, `dy` (numbers): scroll deltas in **video
pixels** (section 7) with **natural-scrolling sign** (content follows the
fingers: fingers moving down produce positive `dy` and the scrolled content
moves down).

**`magnify`** (additive, no `pv` bump) carries `delta` (number): an
incremental magnification step as a fraction (0.1 = zoom in 10%, negative
zooms out). `delta` 0 means the pinch ended; senders also close a gesture
that has been silent for 0.5 s. The official sender posts a macOS magnify
gesture event when the system supports it, otherwise ignores the pinch. Peers that predate it
ignore the unknown type, as section 6 requires.

**`pencil`** (pv 3) carries `phase` (string): `"down"`, `"move"`, `"up"`,
or `"hover"`; `x`, `y`: normalized position; `pressure` (number): 0 to 1;
`azimuth`, `altitude` (numbers): stylus orientation in radians (altitude
pi/2 = perpendicular to the screen); `rotation` (number): barrel roll in
radians, currently always 0; `t`: as in `touch`. A `"move"` while the pen
is up is a hover move.

**`proximity`** (pv 3) carries `entering` (bool) and the normalized `x`,
`y` where the stylus entered or left hover range.

**Pencil fallback (normative):** a receiver MUST NOT send `pencil` or
`proximity` to a sender whose `pv` is below 3; it MUST degrade the stylus
to `touch` events instead. (An old sender would ignore the unknown types
and the stylus would go dead; the fallback keeps it usable.)

**`stats`** is free-form telemetry the sender only logs, so both ends stay
diagnosable from one log file. The official receiver sends it every ~5 s
with fields like `transport`, `fps`, `mbps`, `e2e50`, `e2e95`, `enc50`,
`rtt`, `stalls`, `dec50`, `ph50`, `ph95`, `offsetKnown`. No field is
normative; senders MUST accept any object.

**`sleeping`** and **`closing`** let the
sender distinguish "device locked, it will come back" (keep listening for a
wake, tear the display down in the meantime) from "user quit the app" (end
the session, stop redialing). Both are courtesy messages sent best-effort
right before the receiver closes the connection; senders MUST NOT rely on
receiving them (a cut cable produces neither).

A sender MAY also send `closing` when its user disconnects the device. A
receiver that keeps its last picture on screen while waiting for a reconnect
SHOULD then drop it at once. Such a receiver MUST mark a kept picture as not
live and SHOULD drop it after the sender's grace period (20 s on WiFi).
Receivers that do not know the message ignore it.

### 6.2 Sender to receiver

These ride the same connection as video and MUST satisfy the demux rule of
section 4.

| `type` | Since | Fields | Purpose |
|---|---|---|---|
| `pong` | pv 1 | `t`, `mt` | Clock-sync reply |
| `ping` | pv 1 | `drops`?, `encDrops`?, `netDrops`?, `pending`?, `inp50`?, `inp95`?, `capFps`? | Liveness + sender health |
| `cursor` | pv 1 | `x`?, `y`?, `v` | Cursor position/visibility |
| `cursorImg` | pv 1 | `nw`, `nh`, `ax`, `ay`, `png` | Cursor sprite |
| `welcome` | pv 2 | `pv`, `min` | Sender's side of the version handshake |
| `updateRequired` | pv 2 | `target`, `store`, `message` | Peer must update to continue |
| `streamConfig` | pv 3 (additive) | `codec`, `width`, `height`, `framesPerSecond` | Selected video operating point |

**`pong`** echoes the `t` from the receiver's `ping` unchanged and adds
`mt`: milliseconds since the Unix epoch on the sender's clock at the moment
of the reply. See section 8.1.

**`ping`** (sender-to-receiver) is primarily a liveness beat (section
8.2). The official sender piggybacks send-side health counters on it for
the receiver's performance overlay: `encDrops`/`netDrops` (frames dropped
at the encoder / network stage), `drops` (legacy combined counter, superseded
by `encDrops`), `pending` (in-flight sends), `inp50`/`inp95` (input latency
percentiles, ms), `capFps` (capture rate). All fields optional,
informational only. Note the asymmetry: the receiver's `ping` solicits a
`pong`; the sender's does not.

**`cursor`**: `v` is 1 (visible) or 0 (hidden). When visible, `x`, `y`
give the normalized position (section 7); when hidden they MAY be absent.
A custom sender also sends `a`, the `q` of the last `pointer` it applied
(0 before any), and `pw`/`ph`, the streamed display's size in points. The
position then already includes that move, so a receiver can draw the cursor
at this position plus its pointer moves numbered above `a`.
The cursor rides the control path rather than being baked into the video
so it moves at input rate, not at video latency; the official sender emits
up to 120 updates/s, deduplicated by movement threshold. Receivers without
cursor rendering MAY ignore both cursor messages.

**`cursorImg`** delivers the current cursor sprite: `png` is the base64 of
a PNG (kept under 24000 bytes pre-encoding, see section 4); `nw`, `nh` are
the sprite's width/height **normalized to the display size**, so the
receiver can scale it without knowing the sender's HiDPI factor; `ax`, `ay`
are the hotspot **normalized within the sprite** (0..1 of its own size).
Sent when the sprite changes and re-sent after reconnects.

### 6.3 Cursor side channel (UDP)

Cursor positions share the TCP connection with video frames of several
hundred KB. Over WiFi one late frame holds every cursor update queued
behind it (head-of-line blocking), and the cursor stutters while the video
is fine. The side channel moves the position messages, and only those, onto
UDP where a lost or late datagram costs nothing: the next one supersedes it.

* **Capability-gated and optional.** A receiver that offers it binds a UDP
  listener (the official receiver uses TCP port + 1, so 9001 by default)
  and advertises the port as `hello.cursorPort`. A sender that sees no
  `cursorPort`, or cannot reach it, MUST keep sending `cursor` over TCP.
  Either side may lack the feature with no loss beyond cursor smoothness.
* **Bindings.** WiFi/LAN only. usbmuxd (section 2.2) tunnels TCP streams
  and cannot carry UDP; a sender on the USB binding MUST ignore
  `cursorPort`. The sender dials the same host the TCP connection reached.
* **Datagram format.** One datagram is one `cursor` message (section 6.2)
  as UTF-8 JSON, without the 4-byte length prefix, plus `s` (unsigned
  integer): a sequence number that starts at 1 and increments by one per
  datagram sent, e.g. `{"type":"cursor","x":0.4210,"y":0.7735,"v":1,"s":88}`.
  Nothing but `cursor` messages travel here; `cursorImg` stays on TCP
  because a sprite must arrive intact.
* **Sequence semantics.** The receiver keeps the highest `s` seen and MUST
  drop any `cursor` message — datagram or TCP frame — whose `s` is not
  greater than it (UDP reorders, and around a path switch a TCP frame
  queued behind video can arrive after a newer datagram). The sequence is
  per TCP session: it restarts when the TCP connection is (re-)established
  and runs across both paths. The receiver resets its tracker on every new
  TCP connection and on every new UDP flow, and accepts datagrams only
  from the most recently seen flow. A TCP `cursor` frame without `s` (an
  older sender) applies unconditionally.
* **Delivery confirmation.** `.ready` on a UDP socket proves only a local
  route — a firewalled port would swallow the cursor silently. On the
  first accepted datagram of a flow the receiver sends `cursorAck` (a
  control message with no other fields) over TCP. Until it arrives the
  sender MUST keep mirroring every position onto TCP (same `s`, so the
  receiver deduplicates); if no ack arrives within a few seconds the
  sender SHOULD drop the UDP flow and stay on TCP. A receiver that stops
  listening mid-session SHOULD re-send `hello` without `cursorPort` to
  withdraw the offer.
* **Mixing.** A sender MAY switch between UDP and TCP for `cursor` at any
  time. Both deliver into the same cursor state on the receiver.
* **Firewall note.** A receiver offering the channel now also listens on
  UDP (port + 1 for the official receiver). The official Mac receiver
  therefore needs UDP 9001 open in addition to TCP 9000.

### 6.4 Cable upgrade (`hello.addrs`)

A Mac-to-Mac cable — Thunderbolt/USB4 (Thunderbolt Bridge) or plain USB-C
on recent macOS (host-to-host networking, gated by the "allow accessory"
consent on each Mac) — appears as a network interface on both ends. It is
always the better path than WiFi, but nothing guarantees a Bonjour dial
lands on it: mDNS resolution under an interface-restricted dial can stall,
and an unrestricted dial races all resolved addresses and often keeps
WiFi.

`hello.addrs` closes the gap. A receiver that can carry a session over a
host-to-host cable (today: a Mac — a cabled phone reaches the sender over
usbmuxd instead, and a phone's advertised WiFi address would only invite
a false "upgrade" onto a path that still crosses its radio) lists the
addresses it is reachable on; a sender whose live TCP session runs over WiFi SHOULD
periodically probe those addresses (link-local IPv6 re-scoped to each of
its own plausible interfaces) with WiFi forbidden, and on the first probe
that connects over a non-WiFi path, move the session onto it: the probe
connection simply becomes the session connection, and the receiver's
newcomer handling (a newcomer proves itself with bytes before it may
replace a live session) swaps it in cleanly. The abandoned WiFi socket is closed
by the sender. A sender already on a wired path, or on the USB (usbmuxd)
binding, does not probe.

The upgrade is one-way by design. When the sender judges that a session
rides the direct host-to-host cable — a wired path, to a link-local peer
address (fe80::/10 or 169.254/16), on a receiver class that can be cabled
(today: a Mac; all three conditions, since link-local peers also occur on
bridged or DHCP-less LANs where no cable joins the two machines) — it
SHOULD treat the death of that connection as intent and end the session
rather than redial over WiFi: pulling the cable is how a person
deliberately ends a session, and a WiFi fallback would resurrect what
they just closed. Every other session death keeps the reconnect loop: a
radio drop is never intent, and a routed wired path (a docked sender
streaming to a receiver on WiFi) going quiet says nothing about a cable.
Once a sender decides to redial, the dial's own failures follow the
normal reconnect rules — only the death of the live cable connection
itself is intent.

**`welcome`**: the sender's `pv` and `min` (the oldest receiver `pv` it
still supports). Sent in response to every `hello`. A receiver whose own
`pv` policy is not met by the sender (`welcome.pv < ` its minimum) is the
only party that can detect an outdated sender and SHOULD tell its user to
update the sender. A receiver that never gets a `welcome` at all is talking
to a pre-pv-2 sender and MUST assume sender `pv` 1.

**`updateRequired`**: the sender declares the pairing unsupported until the
receiver updates. `target` names the end that must act (`"ios"` today),
`store` is a platform-appropriate update URL, `message` is user-facing
prose. Receivers SHOULD surface it prominently and stop expecting video —
but MUST NOT depend on the video actually stopping: the official sender
currently keeps streaming after sending it and relies on the receiver to
block its own UI. At `pv` 3 this is only sent when
`hello.pv < welcome.min`, which never happens while `min` is 1; the
machinery exists so a future floor raise degrades into a clear message
instead of a silent failure.

**`streamConfig`** announces the sender's selected video configuration before
the first video frame and again after a reconnect or stream reconfiguration.
`codec` is a lowercase token (`"h264"` today); `width` and `height` are encoded
pixels; `framesPerSecond` is the maximum submission rate. Receivers MUST ignore
unknown fields. A receiver that gets video without `streamConfig` MUST assume
the legacy H.264 stream. A sender MUST NOT select a non-H.264 codec unless the
receiver affirmatively advertised it in `videoCaps`.

### 6.5 Video capabilities and legacy decode ceiling

Each `hello.videoCaps` entry is an object with a required lowercase `codec`
token and these optional positive integer limits:

| Field | Meaning |
|---|---|
| `maxWidth`, `maxHeight` | Maximum encoded raster for that entry |
| `maxFrameRate` | Maximum stream rate for that entry |
| `maxPixelsPerSecond` | Maximum encoded pixel throughput for that entry |

All limits present in one entry apply **together**. Multiple entries for the
same codec are alternative supported envelopes; they are not maxima that may
be freely combined. Unknown codecs and fields MUST be ignored. The sender
intersects a receiver entry with its own encoder constraints and the requested
desktop/quality policy, then reports the result with `streamConfig`.

The official receiver currently advertises H.264 only. This structure makes a
future codec additive without changing the meaning of panel dimensions or
assuming support from a peer that merely ignored an unknown field.

The current H.264 sender also enforces the High@L5.2 frame-size and
macroblock-rate limits locally. For a 16:9 5K source that codec rule selects
4096×2304 at 55 FPS; it is not a receiver-model or 5K-iMac exception. A future
codec supplies its own encoder constraints while using the same capability
intersection and `streamConfig` announcement.

`hello.maxEncodeWide` / `maxEncodeHigh` is the legacy H.264 decode ceiling:

`hello.pixelsWide/High` sets the desktop size, and without further
information it also sets the stream size — but a big panel says nothing
about the decoder behind it. Measured end to end, H.264 hardware decode
stops below 5120 pixels wide on every Mac tested, current models
included: a 5K panel asking for a 5K H.264 stream gets a session the
receiver cannot sustain, which degrades confusingly instead of failing
cleanly.

Both fields are optional and additive (no `pv` bump). A receiver MAY
advertise the largest stream, in pixels, it can actually decode at
frame rate; a sender that understands the fields SHOULD keep the
desktop at the announced panel size and, when the stream it would
encode exceeds the ceiling, scale the stream down to fit inside it,
preserving aspect. A ceiling the stream already fits inside changes
nothing, and a receiver that omits the fields gets the previous
behavior (stream size follows the announced pixels and the sender's
quality setting). Derive advertised ceilings from measured playback: a
decode session that merely creates successfully proves nothing.

During migration, a receiver MAY send both the legacy ceiling and
`videoCaps`. A sender that understands both MUST satisfy both. Receiver limits
do not replace sender validation: the sender must independently keep its H.264
raster and rate within the selected encoder's constraints.

### 6.6 Fork extensions (custom)

The custom fork of the apps adds the messages below. They are **additive and
need no `pv` bump**: a peer that does not know them ignores them (section 6),
and a sender or receiver that never sends them simply gets the stock
behavior. Receivers announce `hello.localControls: true` when they draw their
own control bar and run the pointer logic themselves (trackpad mode).

Receiver to sender:

| `type` | Fields | Purpose |
|---|---|---|
| `setMode` | `mode` (`"extend"` or `"mirror"`) | Switch the sender between extending and mirroring; the sender rebuilds this receiver's session (custom build: the choice is remembered per device) |
| `pointer` | `dx`, `dy`, `q`? | Relative pointer move, in desktop points, acceleration already applied by the receiver; `q` numbers it (increasing) so the receiver can predict the cursor (see `cursor.a`) |
| `pointerMode` | `mode` (`"touch"`/`"trackpad"`) | The receiver's pointer mode changed; in mirror mode, switching to trackpad brings a cursor left on another screen back onto the mirrored one |
| `button` | `button` (`"left"`/`"right"`), `down`, `clicks`?, `x`?, `y`? | Mouse button at the current cursor position (`x`, `y` optionally normalized, section 7); `clicks` defaults to 1 |
| `text` | `s`, `mods`? | Text to type; `mods` bits: 1 command, 2 option, 4 control, 8 shift (default 0). The sender types any text that is not a single key of the current layout as Unicode, in pieces of at most 16 UTF-16 units per keyboard event |
| `key` | `code`, `mods`? | A Mac virtual key code, 0..127 (Return is 36, Tab 48, Delete 51, arrows 123-126); same `mods` bits |
| `setDisplay` | `id` | Mirror mode only: mirror the Mac screen whose CGDisplay UUID is `id` (from `displays`). Ignored in extend mode and for an unchanged `id` |

Sender to receiver:

| `type` | Fields | Purpose |
|---|---|---|
| `displays` | `list`, `selected`? | The Mac screens that can be mirrored and the one in use |
| `streamConfig` | adds `mode` | In addition to the fields of section 6.5, the sender's current mode (`"extend"` or `"mirror"`), so the receiver can show its switch |
| `remoteHost` | `fp`, `addrs`, `port`, `sig` | The Mac's current remote-access addresses, so a device paired for remote access follows a changed IPv6 prefix (section 2.4.5) |

The remote-access binding (section 2.4) also defines `rauth`, the first
frame in each direction of a remote session. It is part of session
establishment, not a control message: it is never sent once `hello` has
been exchanged, and a peer that receives it later MUST ignore it.

**`displays`**: `list` is an array of `{"id", "name", "w", "h", "main"}`:
`id` is the screen's CGDisplay UUID (stable across reboots and display
renumbering), `name` its localized name, `w`/`h` its size in pixels, `main`
whether it is the Mac's main screen. OpenDisplay's own virtual displays are
left out. `selected` is the `id` currently mirrored (or about to be). The
sender sends it after every `hello`, whenever a capture starts and when the
Mac's screen configuration changes, in both modes; a receiver only needs to
offer a picker while mirroring. Without a stored choice the sender mirrors
the main screen, then the first one; a chosen screen that is unplugged falls
back the same way without forgetting the choice.

```json
{"type":"displays","list":[{"id":"37D8832A-2D66-02CA-B9F7-8F30A301B230","name":"Built-in Retina Display","w":3024,"h":1964,"main":true}],"selected":"37D8832A-2D66-02CA-B9F7-8F30A301B230"}
{"type":"setDisplay","id":"37D8832A-2D66-02CA-B9F7-8F30A301B230"}
```

**Dictation** needs no message of its own: the iPadOS keyboard's dictation key
is not used; the receiver transcribes locally (mic button in its control bar)
and sends the final text of each utterance as `text` messages (with `key` 36 for a line break).

## 7. Coordinate spaces and units

The most common third-party bug is a unit mismatch, so here is every space
in one table. "Video space" is the decoded video image; its pixel size
comes from the SPS (section 5.2), and it always fills the receiver's
display area (the receiver letterboxes/scales as it sees fit; input is
normalized against the video, not the screen, so this never affects the
sender).

| What | Space | Units | Origin / sign |
|---|---|---|---|
| `hello.pixelsWide/High` | physical panel | pixels | current orientation |
| `hello.scale` | none | UI scale factor | n/a |
| `touch.x/y`, `pencil.x/y`, `proximity.x/y` | video | normalized 0..1 | top-left, x right, y down |
| `scroll.dx/dy` | video | **pixels** (not normalized) | natural-scrolling sign |
| `cursor.x/y` | video | normalized 0..1 | top-left |
| `cursorImg.nw/nh` | display | normalized to display width/height | n/a |
| `cursorImg.ax/ay` | sprite | normalized to sprite width/height | top-left of sprite |
| `pencil.azimuth/altitude/rotation` | physical | radians | altitude pi/2 = perpendicular |
| `ping.t`, `pong.t/mt`, telemetry `cap`/`snd`, `touch.t` | wall clock | ms since Unix epoch | see 8.1 for whose clock |

## 8. Time and liveness

### 8.1 Clock synchronization

The receiver measures the clock offset to the sender NTP-style over
`ping`/`pong`:

1. Receiver sends `ping` with `t = t1` (its clock).
2. Sender replies `pong` with the same `t` and `mt` (its clock).
3. Receiver, at arrival time `t2`, computes `rtt = t2 - t1` and
   `offset = mt - (t1 + t2) / 2`.

The official receiver discards samples with `rtt < 0` or `rtt >= 2000` ms,
keeps the last 15, and uses the offset of the **minimum-RTT sample** (the
sample least distorted by queueing). The offset feeds two things: mapping
the video telemetry prefix (`cap`, `snd`) onto the receiver's clock for
end-to-end latency, and stamping `touch.t`/`pencil.t` in the sender's
clock. All of this is measurement plumbing: an implementation that skips it
loses latency numbers and input timestamps, nothing else.

### 8.2 Liveness (normative)

Each end treats prolonged silence as a dead link:

* The official sender reconnects after **more than 5 s** without any bytes
  from the receiver.
* The official receiver drops the connection after **more than 5 s**
  without any bytes from the sender (a static screen produces no video
  frames, so this matters).

Therefore each end MUST transmit *something* at least every ~5 s while the
connection is up. The `ping` messages exist for exactly this; both official
apps send theirs every **2 s**. An implementation MAY use different
timeouts but SHOULD keep the 2 s ping cadence so it stays comfortably
inside its peer's window.

Custom build: on WiFi both ends wait **12 s** instead of 5 s, each dial
attempt gets 10 s and the grace is 20 s. WiFi stalls of several seconds are
common with two receivers connected, and redialing during one prolongs it.
A device that is not advertising its Bonjour service is dialed only every
30 s, and at once when the service comes back.

Before that, after **4 s** of silence on a paired WiFi session, the sender
dials one spare connection to the address in use and keeps the current one.
If the current connection delivers bytes first, the spare is closed; if the
spare completes its TLS handshake first, the session moves onto it (the
receiver's newcomer handling, as in section 6.4). One spare at a time, each
replaced after 4 s, so a stalled network is not flooded with handshakes.

On a remote-access session (section 2.4) the silence window is 15 s, and
reconnection is the device's job, since the Mac cannot dial it (2.4.6).

Reconnection policy is the dialing sender's business, not the protocol's.
For the record, the official sender: redials ~1 s after a failure, gives
each dial attempt 5 s (a dial to a withdrawn Bonjour name hangs forever
otherwise), and gives a previously connected device a **10 s grace**
before declaring the session over. It ends sooner when the evidence is
unambiguous: after `closing`, after a few actively refused dials in a row
(reachable device, nothing listening), or when the receiver's Bonjour
service withdraws while the connection is down. `sleeping` also ends the
session, but the sender keeps waiting for the device to come back.

## 9. Session lifecycle

```mermaid
sequenceDiagram
    participant R as Receiver
    participant S as Sender
    Note over R: listen on TCP :9000, advertise (id, pv)
    Note over S: discover via Bonjour, or pick a USB device
    S->>R: TCP connect
    R->>S: hello (panel, scale, id, pv)
    Note over S: size and create the display, start capture
    S->>R: welcome (pv, min) [pv 2+]
    alt hello.pv below welcome.min
        S->>R: updateRequired (target, store, message)
        Note over R: blocking update screen, ignore any video
    else compatible
        S->>R: video frames (IDR first: SPS + PPS + slices)
        S->>R: cursorImg, cursor (as the cursor changes)
        par every 2 s, both directions
            R->>S: ping (t)
            S->>R: pong (t, mt)
            S->>R: ping (sender health)
        end
        R->>S: touch / scroll / pencil / proximity
        R->>S: kf (when decode is lost)
        S->>R: IDR video frame
        R->>S: stats (every ~5 s)
        R->>S: hello with swapped dimensions (rotation)
        Note over S: rebuild display, stream restarts with new SPS/PPS + IDR
    end
    R->>S: sleeping or closing (best-effort)
    Note over R,S: connection closes
```

Rules already stated elsewhere, gathered:

* `hello` first, on every connection (6.1). Video starts only after it.
* First frame after (re)connect is an IDR (5.3).
* Rotation is a re-`hello` on the live connection, not a reconnect (6.1).
* A new inbound connection replaces the current one (section 1).
* Silence over ~5 s is death (8.2); `sleeping`/`closing` are best-effort
  courtesies, absence of them means nothing (6.1).
* Custom build: on a remote session, `rauth` in both directions (device
  first) precedes `hello`, and nothing else is read or sent before it
  checks out (2.4.4).

## 10. Versioning and evolution

Mechanics at a glance (the policy behind them lives in COMPATIBILITY.md):

* `pv` is a single integer, bumped **only when the wire changes**, never
  per release. Current: **3**.
* A peer that advertises no `pv` anywhere (TXT, `hello`, `welcome`) **is**
  protocol 1.
* Each side declares the oldest peer it supports (`welcome.min` on the
  wire; both official apps currently declare 1). `hello.pv < welcome.min`
  triggers `updateRequired`; `welcome.pv` below the receiver's own floor
  triggers a "update the sender" surface on the receiver.
* **Additive changes are free**: new optional fields and new message types
  need no bump, because unknown types and fields MUST be ignored (section
  6). Features that need both ends (like `pencil`) gate on the peer's `pv`
  and degrade below it.
* **Breaking changes are two-phase** (support both, saturate, then raise
  the floor and drop the old path). Never silent.

### State of the wire

| `pv` | Introduced |
|---|---|
| 1 | Baseline: framing, demux heuristic, video format, `hello`, `ping`/`pong`, `touch`, `scroll`, `kf`, `stats`, `cursor`, `cursorImg`, Bonjour TXT `id` |
| 2 | Version handshake: `pv` in `hello` and TXT, `welcome`, `updateRequired`, `sleeping`, `closing` |
| 3 | `pencil`, `proximity`; below pv 3 the receiver degrades stylus to `touch` |
| 3 (additive) | `hello.cursorPort` and the UDP cursor side channel (6.3); optional, no bump |
| 3 (additive) | `hello.videoCaps`, `displayMaxFrameRate`, and `streamConfig` (6.5); legacy peers remain implicit H.264 |
| 4 (reserved) | Typed frame header replacing the section 4 demux heuristic (two-phase migration) |

---

## Appendix A: Minimal implementations

What a third-party client actually has to do, distilled. MUSTs from the
body of the spec apply; this is the checklist form.

**A minimal receiver** (turn a device into a display, no input):
listen on 9000 (advertise via Bonjour if WiFi discovery is wanted), send
`hello` on connect, send `ping` every 2 s, deframe, apply the section 4
demux, feed video frames to an H.264 decoder honoring section 5 (skip the
telemetry prefix, watch for SPS/PPS changes), send `kf` when decode is
lost, ignore every control message it does not care about. `pong`
handling, stats, cursor rendering, and input are all optional layers on
top. The 74-line `tools/fake-receiver.swift` in this repository is a
working (video-discarding) example of the skeleton.

**A minimal sender**: discover or be told an address, dial 9000, wait for
`hello`, reply `welcome`, encode H.264 per section 5 (4-byte start codes,
SPS/PPS on every IDR, one picture per frame), send an IDR on connect and on
`kf`, send `ping` every 2 s, ignore unknown control types. Input injection
(`touch`, `scroll`, `pencil`) and cursor forwarding are optional layers.

## Appendix B: Implementer's notes (non-normative)

How the official apps fill in the parts the spec deliberately leaves open,
recorded as hints for porters:

* **Sender, display:** macOS `CGVirtualDisplay` (private API) sized from
  `hello`, captured with ScreenCaptureKit, encoded with VideoToolbox in
  real-time mode, no B-frames, periodic keyframes off (IDRs only on demand).
  Linux equivalents that third parties have used: a headless Wayland
  output; on Windows, an indirect display driver.
* **Sender, input:** `CGEvent` for touch-as-mouse and scroll, tablet
  events for pencil.
* **Receiver, decode/present:** VideoToolbox decode into
  `AVSampleBufferDisplayLayer` (or a Metal layer). Android ports use
  `MediaCodec` + `SurfaceView`.
* **USB from non-Mac senders:** libimobiledevice's usbmuxd implementation;
  `iproxy` demonstrates the tunnel. For non-Apple *receivers*, defining an
  analogous binding (e.g. `adb reverse tcp:9000 tcp:9000`) is enough.
* The sender logs receiver `stats` lines prefixed `PHONE-STATS`, so one
  log file tells the whole story when debugging a session.

## Appendix C: Document history

This file is versioned by git; the authoritative change log is
`git log -- PROTOCOL.md`. Substantive revisions:

| Date | Change |
|---|---|
| 2026-08-19 | Initial specification, written against `pv` 3 |
| 2026-08-26 | Additive: `hello.cursorPort` and the UDP cursor side channel (section 6.3) |
| 2026-10-11 | Custom build: section 1 no longer claims there is no TLS; paired WiFi binding with TLS 1.2 PSK (section 2.3); remote access binding with USB pairing, Secure Enclave identities, `rauth` and `remoteHost` (sections 2.4, 6.6) |
