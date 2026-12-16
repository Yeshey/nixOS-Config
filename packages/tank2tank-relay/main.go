// S1 STAGING relay daemon — minimal go-libp2p EnableRelayService node.
//
// Contract (runbook Step 2 / directive 16:45): Circuit Relay v2 reservations
// ONLY. No DHT, no Bitswap, NO gameplay GossipSub forwarding (this daemon
// never subscribes to the gameplay topic). DISCOVERY-ONLY exception
// (#29953773, s2-pubsub60-011go/012fwd): with zero gossipsub, discovery
// broadcasts never reach peers through the relay (0KB/s at 60/60 joins) —
// the daemon now runs gossipsub subscribed ONLY to the discovery topic
// (_peer-discovery._p2p._pubsub), the go analogue of
// kubo-pubsub-forward.sh DISCOVERY_ONLY=1. Gameplay bytes stay
// structurally 0 through this relay. Tuned caps (go-libp2p v0.52
// Resources): MaxReservations (env STRESS_MAX_RESERVATIONS, default 2500),
// MaxReservationsPerIP/ASN (env-tunable, defaults high for loopback staging
// where every generator shares 127.0.0.1 — prod must set real per-IP/ASN
// caps), ConnectionManager watermarks, no per-connection data/duration
// limit (Limit=nil → prod Kubo parity, no 128KiB/2min kill). The S1 gate
// (2000 reservations, zero NO_RESOURCES, FD<50%, zero leak) is measured
// against THIS daemon by the same S0 harness (--relay <addr>).
//
// Exposure (SHIP FREEZE 2026-12-15, docs/DEPLOY_TONIGHT.md): prod shape —
// WebTransport + WebRTC-Direct on udp/4101 (v4+v6, certhash-pinned, no CA)
// + WS on loopback 127.0.0.1:4102 behind Caddy TLS :443. STRESS_RELAY_LISTEN
// overrides the WS listen for staging (default loopback tcp/0).
// NEVER deploy to prod skyloft without human approval of the diff.
//
// #29953775 hop fix: go-libp2p v0.52 relaysvc only INSTANTIATES the relay
// service (SetStreamHandler /hop) after EvtLocalReachabilityChanged=
// Public. This loopback daemon has no AutoNAT peer (public bootstrappers
// are allowlist-refused) so reachability stays Unknown forever: /hop is
// never registered, identify never advertises it, and js-libp2p circuit
// dials fail `could not negotiate /libp2p/circuit/relay/0.2.0/hop` —
// (S1's 2000-reservation gate passed against a daemon built BEFORE
// v0.52's relaysvc gating — reservations and hops both need the Relay
// instance; force-public is correct for a staging daemon whose listen
// addr IS its exposure). ForceReachabilityPublic
// makes the loopback staging daemon behave like the deployed relay it
// stands in for; prod Kubo sets real reachability via AutoNAT.
//
// #29953775 hop fix: go-libp2p v0.52 relaysvc only INSTANTIATES the relay
// service (SetStreamHandler /hop) after EvtLocalReachabilityChanged=
// Public. This loopback daemon has no AutoNAT peer (public bootstrappers
// are allowlist-refused) so reachability stays Unknown forever: /hop is
// never registered, identify never advertises it, and js-libp2p circuit
// dials fail `could not negotiate /libp2p/circuit/relay/0.2.0/hop` —
// (S1's 2000-reservation gate passed against a daemon built BEFORE
// v0.52's relaysvc gating — reservations and hops both need the Relay
// instance; force-public is correct for a staging daemon whose listen
// addr IS its exposure). ForceReachabilityPublic
// makes the loopback staging daemon behave like the deployed relay it
// stands in for; prod Kubo sets real reachability via AutoNAT.
//
// Stats: emits RELAY_STATS JSON every 2s on stdout (same shape as the JS
// S0 relay). Reservation count comes from the relay service's own store
// via reflection-free best effort: peers holding a /p2p-circuit listen
// addr under this host's id in the peerstore (the harness's joinsCompleted
// is the gate number; this is diagnostic).
package main

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log"
	"math"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/libp2p/go-libp2p"
	"github.com/libp2p/go-libp2p/core/crypto"
	"github.com/libp2p/go-libp2p/core/host"
	"github.com/libp2p/go-libp2p/core/network"
	"github.com/libp2p/go-libp2p/core/peer"
	"github.com/libp2p/go-libp2p/p2p/host/resource-manager"
	"github.com/libp2p/go-libp2p/p2p/net/connmgr"
	"github.com/libp2p/go-libp2p/p2p/protocol/circuitv2/relay"
	"github.com/libp2p/go-libp2p/p2p/transport/tcp"
	libp2pwebrtc "github.com/libp2p/go-libp2p/p2p/transport/webrtc"
	"github.com/libp2p/go-libp2p/p2p/transport/websocket"
	webtransport "github.com/libp2p/go-libp2p/p2p/transport/webtransport"
	pubsub "github.com/libp2p/go-libp2p-pubsub"
	ma "github.com/multiformats/go-multiaddr"
)

// loadOrCreateIdentity (SHIP-FREEZE): persistent Ed25519 identity so the
// PeerID baked into bootstrap.json never rotates on restart. File holds
// base64 protobuf-marshaled private key, 0600. Generated once.
func loadOrCreateIdentity(path string) (crypto.PrivKey, error) {
	if path == "" {
		priv, _, err := crypto.GenerateEd25519Key(rand.Reader)
		return priv, err
	}
	if b, err := os.ReadFile(path); err == nil {
		raw, derr := base64.StdEncoding.DecodeString(strings.TrimSpace(string(b)))
		if derr != nil {
			return nil, fmt.Errorf("decode identity %s: %w", path, derr)
		}
		return crypto.UnmarshalPrivateKey(raw)
	}
	priv, _, err := crypto.GenerateEd25519Key(rand.Reader)
	if err != nil {
		return nil, err
	}
	raw, err := crypto.MarshalPrivateKey(priv)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, err
	}
	if err := os.WriteFile(path, []byte(base64.StdEncoding.EncodeToString(raw)+"\n"), 0o600); err != nil {
		return nil, err
	}
	log.Printf("generated persistent relay identity at %s", path)
	return priv, nil
}

func envInt(name string, fallback int) int {
	if v := os.Getenv(name); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return fallback
}

func fdCount() int {
	ents, err := os.ReadDir(fmt.Sprintf("/proc/%d/fd", os.Getpid()))
	if err != nil {
		return -1
	}
	return len(ents)
}

func cpuPercent(prevTotal uint64, prevAt time.Time) (float64, uint64) {
	data, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", os.Getpid()))
	if err != nil {
		return 0, prevTotal
	}
	fields := strings.Fields(string(data))
	if len(fields) < 15 {
		return 0, prevTotal
	}
	utime, _ := strconv.ParseUint(fields[13], 10, 64)
	stime, _ := strconv.ParseUint(fields[14], 10, 64)
	total := utime + stime
	now := time.Now()
	if prevTotal == 0 || now.Equal(prevAt) {
		return 0, total
	}
	const hz = 100.0
	pct := float64(total-prevTotal) / hz / now.Sub(prevAt).Seconds() * 100
	return pct, total
}

func rssBytes() uint64 {
	data, err := os.ReadFile(fmt.Sprintf("/proc/%d/status", os.Getpid()))
	if err != nil {
		return 0
	}
	for _, line := range strings.Split(string(data), "\n") {
		if strings.HasPrefix(line, "VmRSS:") {
			f := strings.Fields(line)
			if len(f) >= 2 {
				kb, _ := strconv.ParseUint(f[1], 10, 64)
				return kb * 1024
			}
		}
	}
	return 0
}

// loggingACL proves the js hop stream ARRIVES (AllowConnect) even when
// negotiation fails upstream, and logs reservations — #29953775 bisect
// evidence. Structurally allow-all (same default as no ACL).
type loggingACL struct{}

func (loggingACL) AllowReserve(p peer.ID, a ma.Multiaddr) bool {
	fmt.Printf("HOPLOG reserve peer=%s addr=%s\n", p.String(), a.String())
	return true
}
func (loggingACL) AllowConnect(src peer.ID, srcAddr ma.Multiaddr, dest peer.ID) bool {
	fmt.Printf("HOPLOG connect src=%s srcAddr=%s dest=%s\n", src.String(), srcAddr.String(), dest.String())
	return true
}

type statsPayload struct {
	PeerID       string  `json:"peerId"`
	Connections  int     `json:"connections"`
	Inbound      int     `json:"inbound"`
	OpenFds      int     `json:"openFds"`
	CPUPercent   float64 `json:"cpuPercent"`
	RSSBytes     uint64  `json:"rssBytes"`
	Reservations int     `json:"reservations"`
	GoRoutines   int     `json:"goroutines"`
	Daemon       string  `json:"daemon"`
}

func main() {
	listen := os.Getenv("STRESS_RELAY_LISTEN")
	if listen == "" {
		listen = "/ip4/127.0.0.1/tcp/0/ws"
	}
	maxReservations := envInt("STRESS_MAX_RESERVATIONS", 3000)
	// Prod caps (SHIP-FREEZE defaults): loopback staging overrides via env
	// (STRESS_MAX_RES_PER_IP=2147483647) since every generator shares
	// 127.0.0.1; production defaults bound NAT-egress squatting.
	maxPerIP := envInt("STRESS_MAX_RES_PER_IP", 128)
	maxPerASN := envInt("STRESS_MAX_RES_PER_ASN", 512)
	privKey, err := loadOrCreateIdentity(os.Getenv("STRESS_RELAY_IDENTITY"))
	if err != nil {
		log.Fatalf("identity: %v", err)
	}
	_ = math.MaxInt32 // staging override value documented above

	// Tunables validated by the S1 gate (2026-12-15 #29953769): the first
	// daemon shipped ConnMgr lowWater=200 + libp2p v0.52 ResourceMgr
	// defaults (System.ConnsInbound 576, Transient.ConnsInbound 160) and
	// every generator plateaued at exactly 187 conns regardless of shard
	// count/stagger — new inbound conns trimmed past lowWater (grace only
	// protects established conns). These are env-tunable so the prod diff
	// carries the same knobs; defaults below are sized for the 2000 gate.
	connLow := envInt("STRESS_CONN_LOW", 2000)
	connHigh := envInt("STRESS_CONN_HIGH", 4500)
	cmgr, err := connmgr.NewConnManager(
		connLow,  // lowWater: trim below this many conns
		connHigh, // highWater: trim above this many conns
		connmgr.WithGracePeriod(time.Minute),
	)
	if err != nil {
		log.Fatalf("connmgr: %v", err)
	}

	// ResourceMgr: v0.52 defaults cap System.ConnsInbound at 576 (and the
	// Transient scope at 160) — both below the 2000-reservation S1 gate.
	// Explicit limits sized for the gate; the FD cap stays under the
	// daemon's LimitNOFILE (runbooks raise it to 65535).
	systemLimits := rcmgr.ResourceLimits{
		ConnsInbound: 8192,
		Conns:        16384,
		FD:           32768,
		Memory:       4 * 1024 * 1024 * 1024,
	}
	transientLimits := rcmgr.ResourceLimits{
		ConnsInbound: 4096,
		Conns:        8192,
		FD:           16384,
		Memory:       2 * 1024 * 1024 * 1024,
	}
	limits := rcmgr.PartialLimitConfig{
		System:               systemLimits,
		Transient:            transientLimits,
		AllowlistedSystem:    systemLimits,
		AllowlistedTransient: transientLimits,
	}.Build(rcmgr.DefaultLimits.AutoScale())
	rcmgrInst, err := rcmgr.NewResourceManager(rcmgr.NewFixedLimiter(limits))
	if err != nil {
		log.Fatalf("resource manager: %v", err)
	}

	// SHIP-FREEZE transports: WT + WebRTC-Direct on udp/4101 (v4+v6,
	// certhash-pinned self-signed via go-libp2p certManager; certs are
	// process-lifetime — PeerID persists via identity file, certhashes
	// rotate on restart, so RE-READ RELAY_ADDR lines after every deploy
	// before updating bootstrap.json; see DEPLOY_TONIGHT.md step 2) +
	// loopback WS behind Caddy TLS. Plain QUIC omitted intentionally.
	udpPort := envInt("STRESS_RELAY_UDP_PORT", 4101)
	listenAddrs := append([]string{listen},
		fmt.Sprintf("/ip4/0.0.0.0/udp/%d/quic-v1/webtransport", udpPort),
		fmt.Sprintf("/ip6/::/udp/%d/quic-v1/webtransport", udpPort),
		fmt.Sprintf("/ip4/0.0.0.0/udp/%d/webrtc-direct", udpPort),
		fmt.Sprintf("/ip6/::/udp/%d/webrtc-direct", udpPort),
	)

	h, err := libp2p.New(
		// #29953775: without this, relaysvc never creates the Relay
		// (reachability stays Unknown on loopback) and /hop negotiation
		// fails despite EnableRelayService. See header note.
		libp2p.ForceReachabilityPublic(),
		libp2p.Identity(privKey),
		libp2p.ResourceManager(rcmgrInst),
		libp2p.ListenAddrStrings(listenAddrs...),
		libp2p.Transport(tcp.NewTCPTransport),
		libp2p.Transport(websocket.New),
		libp2p.Transport(webtransport.New),
		libp2p.Transport(libp2pwebrtc.New),
		libp2p.ConnectionManager(cmgr),
		libp2p.EnableRelayService(
			relay.WithACL(loggingACL{}),
			relay.WithResources(relay.Resources{
				BufferSize:            2048, // #29953775 BUG: omitted literal zeroed upstream default (2048) -> relay copy buffers 0B -> noise handshake stalls. WithResources REPLACES DefaultResources wholesale.
				Limit:                 nil, // no per-conn data/duration cap (Kubo parity)
				ReservationTTL:        time.Hour,
				MaxReservations:       maxReservations,
				// #29953777: MaxCircuits is PER-PEER concurrent circuits (upstream
				// default 16). The #29953769 literal set 64 — with the worker's
				// old dial-everyone policy that let one peer hold 64 relay hops;
				// bounded discovery dials keep legit use well under 16. Env-
				// tunable for the prod diff; default back to upstream 16.
				MaxCircuits:           envInt("STRESS_MAX_CIRCUITS", 16),
				MaxReservationsPerIP:  maxPerIP,
				MaxReservationsPerASN: maxPerASN,
				MaxReservationsPerPeer: 4,
			}),
		),
		libp2p.DisableMetrics(), // stats come from our RELAY_STATS emitter below
		libp2p.UserAgent("tank2tank-s1-staging-relay/0.1"),
	)
	if err != nil {
		log.Fatalf("libp2p: %v", err)
	}
	defer h.Close()

	// Discovery-only gossipsub (#29953773): subscribe ONLY to the
	// discovery topic so peer:discovery broadcasts propagate through
	// this relay. floodPublish mirrors the JS staging relay control
	// plane (discovery is ~200B @2s per peer, bounded). The gameplay
	// topic is NEVER joined — gate stays structural.
	ps, err := pubsub.NewGossipSub(context.Background(), h,
		pubsub.WithFloodPublish(true),
	)
	if err != nil {
		log.Fatalf("gossipsub (discovery-only): %v", err)
	}
	sub, err := ps.Subscribe("_peer-discovery._p2p._pubsub")
	if err != nil {
		log.Fatalf("subscribe discovery topic: %v", err)
	}
	// Diagnostic (#29953774): log every discovery message received so a
	// 2-peer probe can bisect js->go vs go->js pubsub interop failure.
	go func() {
		for {
			msg, err := sub.Next(context.Background())
			if err != nil {
				return
			}
			fmt.Printf("DISC_RX from=%s len=%d\n", msg.ReceivedFrom.String(), len(msg.Data))
		}
	}()

	var wsAddr string
	for _, a := range h.Addrs() {
		if strings.Contains(a.String(), "/ws") && !strings.Contains(a.String(), "/wss") {
			wsAddr = a.String()
			break
		}
	}
	for _, a := range h.Addrs() {
		fmt.Printf("RELAY_ADDR %s/p2p/%s\n", a.String(), h.ID().String())
	}
	fmt.Printf("RELAY_READY %s/p2p/%s\n", wsAddr, h.ID().String())
	fmt.Printf("STAGING_RELAY go-libp2p maxReservations=%d perIP=%d perASN=%d listen=%s discoveryTopicOnly=true\n", maxReservations, maxPerIP, maxPerASN, listen)

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer cancel()

	go func() {
		ticker := time.NewTicker(2 * time.Second)
		defer ticker.Stop()
		var prevTotal uint64
		var prevAt time.Time
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				pct, total := cpuPercent(prevTotal, prevAt)
				prevTotal, prevAt = total, time.Now()
				conns := h.Network().Conns()
				inbound := 0
				for _, c := range conns {
					if c.Stat().Direction == network.DirInbound {
						inbound++
					}
				}
				payload := statsPayload{
					PeerID:       h.ID().String(),
					Connections:  len(conns),
					Inbound:      inbound,
					OpenFds:      fdCount(),
					CPUPercent:   float64(int(pct*10)) / 10,
					RSSBytes:     rssBytes(),
					Reservations: countReservationsInline(h),
					GoRoutines:   runtime.NumGoroutine(),
					Daemon:       "go-libp2p-s1",
				}
				b, _ := json.Marshal(payload)
				fmt.Printf("RELAY_STATS %s\n", b)
			}
		}
	}()

	<-ctx.Done()
	log.Println("staging relay shutting down")
}

// countReservationsInline: peers holding a /p2p-circuit listen addr under
// this host's id (diagnostic; the harness gate reads generator joins).
func countReservationsInline(h host.Host) int {
	count := 0
	self := h.ID().String()
	for _, p := range h.Peerstore().Peers() {
		for _, a := range h.Peerstore().Addrs(p) {
			s := a.String()
			if strings.Contains(s, "/p2p-circuit") && strings.Contains(s, self) {
				count++
				break
			}
		}
	}
	return count
}

