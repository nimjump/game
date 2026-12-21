package handlers

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/valyala/fasthttp"
	"nimjump-backend/game"
)

func TestAdminBossRewardsEndpointsAndClaimFlow(t *testing.T) {
	srv, r, _, _ := setupTestServer(t)
	t.Setenv("ADMIN_USERNAME", "opsadmin")
	t.Setenv("ADMIN_PASSWORD", "super-secret-pass")
	handler := r.Handler

	// 1. Login as admin and capture session cookie
	loginCtx := &fasthttp.RequestCtx{}
	loginCtx.Request.Header.SetMethod(http.MethodPost)
	loginCtx.Request.SetRequestURI("/backend/admin/login")
	loginCtx.Request.Header.Set("Origin", "http://localhost:3000")
	loginCtx.Request.SetBodyString(`{"username":"opsadmin","password":"super-secret-pass"}`)
	handler(loginCtx)
	if loginCtx.Response.StatusCode() != http.StatusOK {
		t.Fatalf("admin login status=%d body=%s", loginCtx.Response.StatusCode(), loginCtx.Response.Body())
	}
	var adminCookie string
	loginCtx.Response.Header.VisitAllCookie(func(key, value []byte) {
		if string(key) == adminCookieName {
			var c fasthttp.Cookie
			if err := c.ParseBytes(value); err == nil {
				adminCookie = string(c.Value())
			}
		}
	})
	if adminCookie == "" {
		t.Fatalf("expected %s cookie from admin login", adminCookieName)
	}

	// 2. Verify /backend/admin/me reports authenticated + configured
	meCtx := &fasthttp.RequestCtx{}
	meCtx.Request.Header.SetMethod(http.MethodGet)
	meCtx.Request.SetRequestURI("/backend/admin/me")
	meCtx.Request.Header.SetCookie(adminCookieName, adminCookie)
	handler(meCtx)
	var meResp struct {
		Authenticated bool `json:"authenticated"`
		Configured    bool `json:"configured"`
	}
	if err := json.Unmarshal(meCtx.Response.Body(), &meResp); err != nil || !meResp.Authenticated || !meResp.Configured {
		t.Fatalf("unexpected /backend/admin/me response: %s", meCtx.Response.Body())
	}

	// 3. Admin sets boss_bounty_reward_nim=12 and boss_kill_reward_nim=4 via POST /backend/admin/config
	cfgCtx := &fasthttp.RequestCtx{}
	cfgCtx.Request.Header.SetMethod(http.MethodPost)
	cfgCtx.Request.SetRequestURI("/backend/admin/config")
	cfgCtx.Request.Header.Set("Origin", "http://localhost:3000")
	cfgCtx.Request.Header.SetCookie(adminCookieName, adminCookie)
	cfgCtx.Request.SetBodyString(`{"boss_bounty_reward_nim":12,"boss_kill_reward_nim":4,"coin_nim_rate":0.5}`)
	handler(cfgCtx)
	if cfgCtx.Response.StatusCode() != http.StatusOK {
		t.Fatalf("admin config POST status=%d body=%s", cfgCtx.Response.StatusCode(), cfgCtx.Response.Body())
	}
	var cfgResp map[string]any
	if err := json.Unmarshal(cfgCtx.Response.Body(), &cfgResp); err != nil {
		t.Fatalf("bad config json: %v", err)
	}
	if cfgResp["boss_bounty_reward_nim"] != float64(12) || cfgResp["boss_kill_reward_nim"] != float64(4) {
		t.Fatalf("expected boss_bounty=12 & boss_kill=4, got %+v", cfgResp)
	}

	// 4. Public /backend/developer-mode exposes updated values for the Godot client
	devCtx := &fasthttp.RequestCtx{}
	devCtx.Request.Header.SetMethod(http.MethodGet)
	devCtx.Request.SetRequestURI("/backend/developer-mode")
	handler(devCtx)
	var devResp map[string]any
	if err := json.Unmarshal(devCtx.Response.Body(), &devResp); err != nil {
		t.Fatalf("bad developer-mode json: %v", err)
	}
	if devResp["boss_bounty_reward_nim"] != float64(12) || devResp["boss_kill_reward_nim"] != float64(4) {
		t.Fatalf("developer-mode mismatch: %+v", devResp)
	}

	// 5. Claiming Boss Bounty pays the live admin value (12), not the old hardcoded 35
	pid := srv.Store.NewGuestPlayerID()
	authSess, err := srv.Store.CreateSession(pid, "", "")
	if err != nil {
		t.Fatalf("CreateSession: %v", err)
	}
	tok := authSess.Token
	quests, err := srv.Store.GetOrCreatePlayerQuests(pid)
	if err != nil {
		t.Fatalf("GetOrCreatePlayerQuests: %v", err)
	}
	srv.Store.UpdateQuestProgressFromReplay(pid, &game.GodotReplayResult{
		ServerScore:         1200,
		Ticks:               1200,
		QuestBossesDefeated: 1,
		QuestHasResult:      true,
	}, quests)

	// Admin tweaks boss_bounty_reward_nim again BEFORE player clicks Claim -> must pay 7!
	tweakCtx := &fasthttp.RequestCtx{}
	tweakCtx.Request.Header.SetMethod(http.MethodPost)
	tweakCtx.Request.SetRequestURI("/backend/admin/config")
	tweakCtx.Request.Header.Set("Origin", "http://localhost:3000")
	tweakCtx.Request.Header.SetCookie(adminCookieName, adminCookie)
	tweakCtx.Request.SetBodyString(`{"boss_bounty_reward_nim":7}`)
	handler(tweakCtx)
	if tweakCtx.Response.StatusCode() != http.StatusOK {
		t.Fatalf("tweak config status=%d body=%s", tweakCtx.Response.StatusCode(), tweakCtx.Response.Body())
	}

	claimCtx := &fasthttp.RequestCtx{}
	claimCtx.Request.Header.SetMethod(http.MethodPost)
	claimCtx.Request.SetRequestURI("/backend/quests/claim?quest_id=" + quests[0].ID)
	claimCtx.Request.Header.Set("Authorization", "Bearer "+tok)
	handler(claimCtx)
	if claimCtx.Response.StatusCode() != http.StatusOK {
		t.Fatalf("quest claim status=%d body=%s", claimCtx.Response.StatusCode(), claimCtx.Response.Body())
	}
	var claimResp map[string]any
	if err := json.Unmarshal(claimCtx.Response.Body(), &claimResp); err != nil {
		t.Fatalf("bad claim json: %v", err)
	}
	if claimResp["reward_nim"] != float64(7) {
		t.Fatalf("expected live admin boss bounty payout 7, got %+v", claimResp["reward_nim"])
	}
}
