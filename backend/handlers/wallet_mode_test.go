package handlers

import (
	"github.com/valyala/fasthttp"
	"net"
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
