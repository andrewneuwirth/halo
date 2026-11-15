# HaloLink

The link between Halo (the Mac notch app) and its iPhone companion: discovery, pairing, an encrypted session, file transfer, clipboard, now playing, remote and Mac actions. One Swift package, no dependencies (Network.framework, CryptoKit, Security), no UIKit or AppKit.

```sh
swift build
swift test                      # 8 tests, about 2 s; the loopback ones open a TCP port on 127.0.0.1
swift run halolink-demo host    # terminal 1: shows the pairing code
swift run halolink-demo client  # terminal 2: type the code, then `text hi`, `play`, `file <path>`, ...
```

## Layout

| File | What it holds |
| --- | --- |
| `Model.swift` | Public types: `LinkDevice`, `LinkState`, `LinkError`, `LinkItem`, `NowPlaying`, `MediaCommand`, `MacAction`, `Transfer`, `LinkEvent`, `DiscoveredHost`; the aliases `HaloLinkTransfer`, `HaloLinkMediaCommand`, `HaloLinkMacAction`, `HaloLinkError` |
| `Wire.swift` | `Message` (every message on the wire), framing, `FrameDecoder`, limits |
| `Crypto.swift` | `CipherState` (ChaChaPoly frames), `SessionKeys` (HKDF), `CPace` (the code exchange) |
| `Channel.swift` | One `NWConnection` carrying frames, plain then encrypted |
| `Handshake.swift` | The client and host halves of pairing and of session authentication |
| `Session.swift` | An authenticated connection: transfers, request/reply matching |
| `HaloLinkHost.swift`, `HaloLinkClient.swift` | The two public classes |
| `PairingStore.swift` | `PairingStore`, `KeychainPairingStore`, `InMemoryPairingStore` |

## Public API

Both apps declare their own `MediaCommand` (Halo) or `Transfer`, `MediaCommand`, `MacAction`, `LinkError` (Halo Phone), and the `HaloLink` enum hides the module name, so `HaloLink.Transfer` cannot be written there: use the `HaloLink...` aliases.

Both classes are `@MainActor @Observable`: read `state` straight from SwiftUI, or follow it with `Observations { host.state }`. Each has one `events` stream; run one `for await` over it for the life of the object, since events queue up until read.

```swift
public enum LinkState { case idle, discovering, connecting, pairing(LinkDevice, code: String?), connected(LinkDevice), failed(LinkError) }

public enum LinkEvent {
    case file(URL)                 // received and verified, in your inbox directory
    case shared(LinkItem)          // text or a link from the phone
    case clipboard(LinkItem)
    case clipboardRequested        // answer with sendClipboard
    case transfer(Transfer)        // progress, both directions
    case nowPlaying(NowPlaying?)   // client only
}
```

### Mac: `HaloLinkHost`

```swift
init(device: LinkDevice, store: PairingStore, inbox: URL)
var state: LinkState                         // .discovering = listening; .pairing(peer, code:) = show the code
var port: UInt16?
var delegate: HaloLinkHostDelegate?          // weak
var acceptsNewDevices: Bool                  // false: unpaired phones are refused, no code appears
let events: AsyncStream<LinkEvent>
func start(port: UInt16 = 0, advertise: Bool = true) async throws
func stop()
func disconnect()
func cancelPairing()
func forget(peerID: String) throws
func sendFile(at: URL, id: UUID = UUID()) async throws   // returns when the phone has verified the checksum
func cancelTransfer(_ id: UUID) async
func sendClipboard(_ item: LinkItem) async throws
func requestClipboard() async throws
func pushNowPlaying(_ nowPlaying: NowPlaying?) async     // remembered and re-sent when a phone connects

protocol HaloLinkHostDelegate {   // @MainActor; return true if you did it
    func haloLink(_ host: HaloLinkHost, perform command: MediaCommand, from peer: LinkDevice) async -> Bool
    func haloLink(_ host: HaloLinkHost, perform action: MacAction, from peer: LinkDevice) async -> Bool
}
```

```swift
let host = HaloLinkHost(device: LinkDevice(id: installID, name: Host.current().localizedName ?? "Mac"),
                        store: KeychainPairingStore(service: "app.newitools.halo.link"),
                        inbox: downloads.appendingPathComponent("Halo"))
host.delegate = self                       // lock, timer, Focus, play/pause: Halo decides and does them
try await host.start()
Task { for await event in host.events {
    switch event {
    case .file(let url): tray.add(url)
    case .shared(.url(let link)): NSWorkspace.shared.open(link)
    case .clipboard(let item): pasteboard.write(item)
    case .clipboardRequested: try? await host.sendClipboard(pasteboard.read())
    default: break
    }
} }
try await host.sendFile(at: droppedFile)   // a file dropped on the tray
await host.pushNowPlaying(current)         // on every change of track, play state or seek
```

The host never locks the Mac, starts a timer or touches playback itself. It hands the request to the delegate and sends back whether the delegate returned true; the phone's call throws `.rejected` on false.

### iPhone: `HaloLinkClient`

```swift
init(device: LinkDevice, store: PairingStore, inbox: URL)
var state: LinkState                         // .pairing(mac, code: nil) = ask the user for the code
var hosts: [DiscoveredHost]
var nowPlaying: NowPlaying?
var autoConnect: Bool                        // default true: connect to a paired Mac when it is found
let events: AsyncStream<LinkEvent>
func startDiscovery()
func stop()
func connect(to host: DiscoveredHost)
func submitPairingCode(_ code: String)
func disconnect()
func isPaired(_ host: DiscoveredHost) -> Bool
func forget(hostID: String) throws
func sendFile(at: URL, id: UUID = UUID()) async throws   // photos are files
func cancelTransfer(_ id: UUID) async
func send(_ item: LinkItem) async throws                 // text or a link
func sendClipboard(_ item: LinkItem) async throws
func requestClipboard() async throws
func send(_ command: MediaCommand) async throws          // .playPause .next .previous .seek(seconds:) .volume(0...1)
func perform(_ action: MacAction) async throws           // .lock .timer(seconds:label:) .focus(on: Bool?)
```

```swift
let client = HaloLinkClient(device: LinkDevice(id: installID, name: UIDevice.current.name),
                            store: KeychainPairingStore(service: "app.newitools.halo.link"),
                            inbox: documents.appendingPathComponent("Inbox"))
client.startDiscovery()                       // paired Macs connect by themselves
client.connect(to: client.hosts[0])           // a new Mac: state becomes .pairing(mac, code: nil)
client.submitPairingCode("482913")            // what the Mac shows
try await client.sendFile(at: photoURL)
try await client.send(.url(sharedLink))
try await client.send(.seek(seconds: 42))
try await client.perform(.timer(seconds: 300, label: "Tea"))
```

`installID` is any string of 1 to 64 bytes that stays the same for the install: make a `UUID().uuidString` once and keep it in `UserDefaults`. Send folders as an archive: `sendFile` takes one regular file.

## Protocol (version 1)

**Discovery.** The Mac listens on a TCP port chosen by the system and advertises it as `_halolink._tcp` with a TXT record: `id` (device id), `name`, `v` (protocol version). The TXT record is a hint for the list of Macs; nothing trusts it.

**Frames.** A 4-byte big-endian length, then the payload. The payload is one `Message` as a binary property list, encrypted after the handshake (ChaCha20-Poly1305, ciphertext then 16-byte tag). Frames are limited to 16 KB before authentication and 32 MB after.

**Messages.** `hello`, `pair`, `ack(id, error)`, `transferOffer`, `transferAccept(id, offset)`, `transferChunk(id, offset, data)`, `transferDone(id)`, `transferCancel(id)`, `clipboard(item)`, `clipboardRequest`, `share(item)`, `nowPlaying(state?)`, `mediaCommand(id, command)`, `action(id, action)`, `error`. Versions must match exactly in `hello`; an unknown message ends the session.

**Handshake, already paired** (key `K` stored on both sides):

```
phone -> Mac   hello(version, device, nonce, session(X25519 public key))
Mac -> phone   hello(version, device, nonce, session(X25519 public key))     or error(notPaired)
both           keys = HKDF-SHA256(secret: X25519 output, salt: K, info: label + SHA256(both hellos))
phone -> Mac   encrypted ack        the Mac hangs up if it does not open
Mac -> phone   encrypted ack
```

**Handshake, pairing** (the Mac shows a fresh 6-digit code):

```
phone -> Mac   hello(version, device, nonce, pair)
Mac -> phone   hello(version, device, nonce, pair(share))     the code is on screen now; or error(busy | pairingLocked | notPaired)
phone -> Mac   pair(share)                                    after the user typed the code
both           keys, K = HKDF-SHA256(secret: exchange output, salt: empty, info: label + SHA256(all three messages))
phone -> Mac   encrypted ack        does not open on the Mac if the code was wrong: pairing fails
Mac -> phone   encrypted ack        both store K under the other's device id
```

The pairing connection carries straight on as the first session.

**Transfers.** The sender hashes the file (SHA-256, streamed), then `transferOffer(id, name, size, sha256)`. The receiver keeps unfinished files in `inbox/.partial/<sha256>.part` and answers `transferAccept(id, offset)` with how many bytes it already has, so a transfer that was cut off resumes there. The sender streams 256 KB `transferChunk`s from that offset, each sent only when the network has taken the one before, so memory stays at one chunk however large the file is. After `transferDone` the receiver hashes what is on disk, moves it into the inbox (the name is reduced to a plain file name; a taken name gets " 2") and answers `ack(id)`, or `ack(id, checksumMismatch)` and deletes the partial file. Either side may send `transferCancel`. Offers from a paired device are accepted without asking.

**Requests.** `mediaCommand` and `action` carry an id; the Mac answers `ack(id)` or `ack(id, rejected)` when its delegate returns. `clipboard`, `share` and `nowPlaying` are one-way. `nowPlaying` carries `position` and `asOf`: the phone advances the position itself while `isPlaying`, so the Mac pushes on change, not every second.

## Security

**Choice: our own handshake over plain TCP, not TLS-PSK.** Pairing has to happen before any shared key exists, so a custom exchange is needed whatever carries the later sessions. Network.framework's pre-shared-key TLS adds little on top: it offers TLS 1.2 PSK suites without forward secrecy, and the listener has no clean way to choose a key per phone. With one handshake for both cases there is one code path to test, and it uses only CryptoKit primitives.

What it gives:

- **Pairing by code.** The code never crosses the network. Both sides turn it into a point on P-256 and exchange `scalar * point` (a CPace-style exchange); they reach the same secret only if the codes match. A device that does not know the code gets one guess per code shown (1 in 1,000,000) and learns nothing it can test offline, and this holds for someone sitting between the two devices as well. A code is used once; five wrong codes lock pairing until `start()` is called again; `acceptsNewDevices = false` turns pairing off.
- **Every later session** proves the stored key from both sides and is encrypted with fresh keys from an X25519 exchange, so a recorded session cannot be read later even if the stored key leaks.
- **Frames** are ChaCha20-Poly1305 with a counter nonce per direction: a changed, dropped, repeated or reordered frame fails to open and ends the session.
- **Unpaired peers** can send a hello and a pair message of at most 16 KB, on at most 8 connections at once, for at most 120 s. No session object exists before both acks.
- **Keys** are 32 bytes per peer, in the Keychain (`KeychainPairingStore`: after first unlock, this device only), behind the `PairingStore` protocol.

Limits, in order of weight:

1. **Not audited.** The code exchange follows CPace's design but is not an implementation of the CPace draft and has had no outside review. The hash-to-point step tries counters until one fits, so its timing depends on the code; that needs timing access during the two minutes a code is live.
2. **A paired phone is fully trusted.** Whoever holds an unlocked paired phone can lock the Mac, control playback and put files of any size in the inbox. Losing the phone means calling `forget(peerID:)` on the Mac.
3. **A stolen key allows impersonation** of that one device until the pairing is forgotten (not reading past traffic).
4. **Anyone on the network can make a code appear** on the Mac while `acceptsNewDevices` is true, as often as they like (only wrong guesses count toward the lock), and can see the Mac's name and device id. Halo may prefer to enable pairing only while its pairing screen is open.
5. **"Local network only" is by convention.** Cellular is excluded and Bonjour does not cross routers, but the port accepts any TCP connection that can reach the Mac. The cryptography is the protection, not the network.
6. **No rate limit on connections** beyond the cap of 8 pending handshakes; a hostile device on the Wi-Fi can keep phones from connecting.

## What the apps add

### Halo (Mac)

- `Info.plist`: `NSLocalNetworkUsageDescription` (for example "Halo talks to your iPhone on this network.") and `NSBonjourServices` = `["_halolink._tcp"]`.
- Entitlements: none while Halo is not sandboxed. If it is ever sandboxed: `com.apple.security.network.server` and `com.apple.security.network.client`.
- Code: a device id kept in `UserDefaults`; one `HaloLinkHost`; the pairing code view driven by `state`; a `HaloLinkHostDelegate` that locks, starts the notch timer, toggles Focus and forwards media commands; `pushNowPlaying` from the Now Playing model with artwork scaled down (it is sent with every push); the `events` loop feeding the tray and the pasteboard; `sendFile` from the tray's drop.

### iPhone app

- `Info.plist`: `NSLocalNetworkUsageDescription` and `NSBonjourServices` = `["_halolink._tcp"]`. Without both, the browser finds nothing and iOS never asks.
- Entitlements: none for the app alone. For the "Send to Mac" Share extension: Keychain Sharing (`keychain-access-groups`, passed as `KeychainPairingStore(accessGroup:)`) so the extension reads the pairing key, and an App Group for the device id; the extension then makes its own `HaloLinkClient` and connects.
- A browser denied by Local Network privacy ends in `.failed(.localNetworkDenied)` (it waits with a DNS policy denial rather than failing).
- Code: iOS drops the connection when the app is suspended, so call `startDiscovery()` when the scene becomes active (paired Macs reconnect by themselves). Copy picked photos and files to a temporary file and pass its URL. Move files from the inbox into Photos or Files. Read `UIPasteboard` only on the user's tap, and answer `.clipboardRequested` only while in front.

## Where it is used

- Halo: `../Mac/Sources/Halo/Link/Link.swift` (`LinkModule`), headless with `Halo --link-check <folder>`.
- Halo Phone: `../Phone/HaloPhone/Link/LiveLinkService.swift`. The end-to-end test against the headless Mac side is in `../Phone/AGENTS.md`.

## Not in this version

- One phone connected at a time; a newly authenticated phone replaces the one before.
- No automatic clipboard sync, by design: both directions are a tap.
- Artwork travels inside every `nowPlaying` push.
- Reconnect after a drop waits a fixed 2 s; no backoff.
