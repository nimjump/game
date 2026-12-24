package handlers

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"github.com/valyala/fasthttp"
	"net"
	"nimjump-backend/game"
	"nimjump-backend/models"
	"testing"
)

func TestExactTunnelPeer(t *testing.T) {
	old := tunnelPeer
	defer func() { tunnelPeer = old }()
	tunnelPeer = net.ParseIP("172.18.0.1")
	var c fasthttp.RequestCtx
	c.SetRemoteAddr(&net.TCPAddr{IP: tunnelPeer})
	c.Request.Header.Set("CF-Connecting-IP", "203.0.113.7")
	if realClientIP(&c) != "203.0.113.7" {
		t.Fatal("tunnel")
	}
	c.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("172.18.0.8")})
	if realClientIP(&c) != "172.18.0.8" {
		t.Fatal("sibling")
	}
}

func TestSignedWalletChannels(t *testing.T) {
	_, _, s, _ := setupTestServer(t)
	if s.CanEarnNIM(s.NewGuestPlayerID()) {
		t.Fatal("guest eligible")
	}
	for _, source := range []string{models.AuthSourceWeb, models.AuthSourceNimiqPay} {
		pub, priv, e := ed25519.GenerateKey(nil)
		if e != nil {
			t.Fatal(e)
		}
		key := hex.EncodeToString(pub)
		addr, e := game.PublicKeyToNimiqAddress(key)
		if e != nil {
			t.Fatal(e)
		}
		c, e := s.NewChallenge()
		if e != nil {
			t.Fatal(e)
		}
		msg := c.Challenge
		h := sha256.Sum256([]byte(fmt.Sprintf("\x16Nimiq Signed Message:\n%d%s", len(msg), msg)))
		sig := hex.EncodeToString(ed25519.Sign(priv, h[:]))
		sess, e := s.VerifyAndLogin(msg, addr, key, sig, "device", source)
		if e != nil || !s.CanEarnNIM(sess.PlayerID) {
			t.Fatal(source, e)
		}
		if _, e = s.VerifyAndLogin(msg, addr, key, sig, "device", source); e == nil {
			t.Fatal("replay")
		}
		if e = s.RegisterPlayerWallet(addr, addr+"A", ""); e == nil {
			t.Fatal("wallet replacement")
		}
	}
}

func TestGuestSubmitNeverSaved(t *testing.T) {
	_, r, st, _ := setupTestServer(t)
	guestID := st.NewGuestPlayerID()
	sess, err := st.CreateSession(guestID, "", "")
	if err != nil {
		t.Fatal(err)
	}
	var ctx fasthttp.RequestCtx
	ctx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 14001})
	ctx.Request.SetRequestURI("/backend/submit")
	ctx.Request.Header.SetMethod("POST")
	ctx.Request.Header.Set("Authorization", "Bearer "+sess.Token)
	ctx.Request.SetBodyString(`{"session":"guest-test-sid-1","seed":"12345","score":500,"ticks":120}`)
	r.Handler(&ctx)
	if ctx.Response.StatusCode() != 200 {
		t.Fatalf("expected 200, got %d", ctx.Response.StatusCode())
	}
	if got, _ := st.Get("guest-test-sid-1"); got != nil {
		t.Fatalf("guest session must NEVER be saved to DB")
	}
}
